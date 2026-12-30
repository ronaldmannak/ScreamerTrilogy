"""Synthetic regressions: no emulator, sockets or game input."""
import io
from pathlib import Path
from tempfile import TemporaryDirectory
import types
import unittest
from unittest.mock import Mock,patch
from live_s1 import Bridge,NotReady,camera_pose,coalesce,publish
import struct
import json


class Guards(unittest.TestCase):
    def bridge(self):
        args=types.SimpleNamespace(base_url='http://127.0.0.1:9099',input=Path('/nonexistent/input.json'),diagnostic_read_only=True,parent_pid=None)
        bridge=Bridge(args);bridge.scene_key=('MAP1',100,200,300);bridge.model_bases=[1234]
        bridge.cached_actors=[{'model':0,'guest_address':500,'list_index':0}];bridge.assets={'epoch':'old'};bridge.pose={'camera':{}}
        return bridge
    def transition(self):
        b=self.bridge()
        b.a.diagnostic_read_only=False
        b.graphics.installed=True
        b.pose=dict(status='race',scene_key=b.scene_key,original_hud_mode=2,
                    camera={'position':[0,0,0]},sample_monotonic_ns=980_000_000)
        b.exact_hud=dict(width=640,height=480,stride=2560,coverage='original-ram-byte-writes',
                         sequence=9,capture_ns=980_000_000,original_hud_mode=2,assets_epoch='old',path='digital')
        return b,dict(b.pose,sample_monotonic_ns=995_000_000,original_hud_mode=1)

    @patch('live_s1.now_ns',return_value=1_000_000_000)
    def test_worker_preserves_published_pixels_across_skipped_hud_captures(self,clock):
        b,cockpit=self.transition()
        template=b.exact_hud
        b.exact_hud=None
        with TemporaryDirectory() as folder,patch('live_s1.LiveAPI') as api, \
                patch('live_s1.S1NativeGraphics') as graphics:
            b.a.state=Path(folder)/'state.json'
            def capture(sequence,mode):
                meta=dict(template,sequence=sequence,original_hud_mode=mode)
                api.return_value.frame.return_value=(str(sequence).encode(),{'sequence':sequence})
                graphics.return_value.hud.return_value=(str(sequence).encode(),meta)
                with patch.object(b.hud_wake,'wait',side_effect=lambda _:setattr(b,'stop',True)):
                    b.frame_worker()
                b.stop=False

            def check_pixels(state,sequence):
                frame=state['framebuffer']
                self.assertEqual(frame['sequence'],sequence)
                self.assertEqual(Path(frame['path']).read_bytes(),str(sequence).encode())
                layer=state['hud']['layers'][0]
                self.assertEqual(layer['sequence'],sequence)
                self.assertEqual(Path(layer['path']).read_bytes(),str(sequence).encode())

            capture(9,2)
            publish(b.a.state,b.state(synchronize=True))
            # The worker can lap the four files before the camera catches up.
            for sequence in (13,14,15,16,17,21):
                capture(sequence,1)
                self.assertIsNone(b.state(synchronize=True))
                check_pixels(json.loads(b.a.state.read_bytes()),9)

            b.accept_pose(cockpit,True)
            incoming=b.state(synchronize=True)
            # More captures can arrive between state selection and JSON replace.
            for sequence in range(22,33):
                capture(sequence,1)
                check_pixels(json.loads(b.a.state.read_bytes()),9)
                check_pixels(incoming,21)
            publish(b.a.state,incoming)
            check_pixels(json.loads(b.a.state.read_bytes()),21)
            check_pixels(b.state(synchronize=True),32)
            self.assertLessEqual(len(list((Path(folder)/'frames').glob('hud-*.bgra'))),4)
            self.assertLessEqual(len(list((Path(folder)/'frames').glob('frame-*.bgra'))),4)

    @patch('live_s1.now_ns',return_value=1_000_000_000)
    def test_expired_race_keeps_only_scene_identity(self,clock):
        b,_=self.transition()
        start=b.state()
        self.assertEqual(start['profile'],'screamer1-original')
        self.assertEqual(start['scene_epoch'],start['assets']['epoch'])
        clock.return_value+=400_000_000
        old=b.state()
        self.assertEqual(old['scene_epoch'],start['scene_epoch'])
        self.assertEqual(old['sample_monotonic_ns'],start['sample_monotonic_ns'])
        self.assertIsNone(old['assets'])
        self.assertFalse(old['hud']['complete'])
        self.assertEqual(old['mode'],'framebuffer')
        for key,value in [('stop',True),('last_error','read failed'),('assets',None),
                          ('graphics_error','bad graphics'),('exact_hud_error','bad layer')]:
            with patch.object(b,key,value):
                self.assertIsNone(b.state()['scene_epoch'])
        for change in [dict(status='menu'),dict(status='attract'),dict(original_hud_mode=0),dict(camera=None)]:
            with patch.dict(b.pose,change):
                self.assertIsNone(b.state()['scene_epoch'])

    @patch('live_s1.now_ns',return_value=1_000_000_000)
    def test_view_switch_wakes_worker_and_accepts_only_matching_capture(self,clock):
        b,pose=self.transition()
        self.assertEqual(b.state(synchronize=True)['mode'],'race')
        b.accept_pose(pose,True)
        self.assertIsNone(b.state(synchronize=True))
        self.assertTrue(b.hud_wake.is_set())
        clock.return_value+=40_000_000
        self.assertIsNone(b.state(synchronize=True))
        b.exact_hud=dict(b.exact_hud,sequence=10,original_hud_mode=1,path='cockpit')
        state=b.state(synchronize=True)
        self.assertEqual(state['mode'],'race')
        self.assertEqual(state['hud']['layers'][0]['path'],'cockpit')

    @patch('live_s1.now_ns',return_value=1_000_000_000)
    def test_hud_can_lead_camera_but_invalid_pairs_never_delay_fallback(self,clock):
        b,pose=self.transition()
        b.state(synchronize=True)
        b.exact_hud=dict(b.exact_hud,sequence=10,original_hud_mode=1,path='cockpit')
        self.assertIsNone(b.state(synchronize=True))
        b.accept_pose(pose,True)
        self.assertTrue(b.state(synchronize=True)['hud']['complete'])
        b.exact_hud=dict(b.exact_hud,assets_epoch='wrong',original_hud_mode=2)
        self.assertEqual(b.state(synchronize=True)['mode'],'framebuffer')

    @patch('live_s1.now_ns',return_value=1_000_000_000)
    def test_view_only_switch_timeout_cannot_reuse_digital_or_advance_clock(self,clock):
        b,pose=self.transition()
        b.state(synchronize=True)
        b.accept_pose(pose,False)
        b.accept_pose(pose,False)
        self.assertIsNone(b.state(synchronize=True))
        clock.return_value+=70_000_000
        state=b.state(synchronize=True)
        self.assertEqual(state['sample_monotonic_ns'],980_000_000)
        self.assertEqual(state['original_hud_mode'],1)
        self.assertEqual(state['mode'],'framebuffer')
        self.assertFalse(state['hud']['complete'])
        b.exact_hud=dict(b.exact_hud,sequence=10,original_hud_mode=1,path='cockpit')
        self.assertEqual(b.state(synchronize=True)['mode'],'race')

    def test_same_map_actor_pointer_replacement_invalidates_all_assets(self):
        b=self.bridge();old=b.scene_key
        with self.assertRaises(NotReady):b.guard_actor(b.cached_actors[0],600,1234,0)
        self.assertIsNone(b.scene_key);self.assertIsNone(b.pose);self.assertIsNone(b.assets)
        self.assertEqual(b.cached_actors,[]);self.assertEqual(old[0],'MAP1')
    def test_same_model_index_new_heap_model_rebuilds(self):
        b=self.bridge()
        with self.assertRaises(NotReady):b.guard_actor(b.cached_actors[0],500,4321,0)
        self.assertIsNone(b.assets)
    def test_actor_model_id_replacement_rebuilds(self):
        b=self.bridge()
        with self.assertRaises(NotReady):b.guard_actor(b.cached_actors[0],500,1234,1)
        self.assertIsNone(b.scene_key)
    def test_invalidation_retires_pending_old_mesh_job(self):
        b=self.bridge();process=Mock();process.poll.return_value=0;log=io.BytesIO()
        b.job=(process,log,Path('/unused'),b.scene_key,Path('/unused'),b.generation)
        b.invalidate_scene('replacement')
        self.assertTrue(log.closed);self.assertIsNone(b.job)
    def test_unchanged_roster_preserves_scene(self):
        b=self.bridge();b.guard_actor(b.cached_actors[0],500,1234,0);self.assertIsNotNone(b.assets)
    def test_same_map_roster_growth_rebuilds_even_when_old_actors_unchanged(self):
        b=self.bridge();table=struct.pack('<3I',500,700,0)
        with self.assertRaises(NotReady):b.guard_roster(table)
        self.assertIsNone(b.scene_key);self.assertIsNone(b.assets)
    def test_disabled_actor_tag_preserves_guarded_identity(self):
        b=self.bridge();b.guard_actor(b.cached_actors[0],0xc0000000|500,1234,0);self.assertIsNotNone(b.assets)
    def test_unused_holes_preserve_original_slot_identity(self):
        b=self.bridge();b.cached_actors[0]['list_index']=1
        b.guard_roster(struct.pack('<4I',0xffffffff,0xc0000000|500,0xffffffff,0))
        self.assertIsNotNone(b.assets)
    def test_hole_moving_existing_pointer_invalidates_scene(self):
        b=self.bridge()
        with self.assertRaises(NotReady):b.guard_roster(struct.pack('<3I',0xffffffff,500,0))
        self.assertIsNone(b.assets)
    def test_failed_export_allows_retry_for_same_map_key(self):
        b=self.bridge();process=Mock();process.poll.return_value=1;process.returncode=1;log=io.BytesIO()
        b.job=(process,log,Path('/unused'),b.scene_key,Path('/unused'),b.generation)
        with self.assertRaises(NotReady):b.poll_job()
        self.assertIsNone(b.scene_key);self.assertIsNone(b.assets);self.assertGreater(b.retry_after,0)
    def test_old_export_generation_cannot_publish_after_replacement(self):
        b=self.bridge();process=Mock();process.poll.return_value=0;process.returncode=0;log=io.BytesIO()
        b.assets=None;b.job=(process,log,Path('/unused'),b.scene_key,Path('/unused'),b.generation-1)
        b.poll_job();self.assertIsNone(b.assets)
    def test_camera_uses_runtime_verified_projection(self):
        c=camera_pose(struct.pack('<6i',0,0,0,10,20,30))
        self.assertEqual(c['position'],[10,20,158]);self.assertEqual(c['projection']['fx'],256)
    def test_sparse_ranges_reject_ram_escape(self):
        with self.assertRaises(ValueError):coalesce([(16*1024*1024,4)])
    def test_normal_wait_miss_is_diagnostic_not_error(self):
        b=self.bridge();b.record_wait(NotReady('Guest is not at a completed-frame wait'))
        self.assertIsNone(b.last_error);self.assertEqual(b.wait_misses,1)
        self.assertEqual(b.last_wait_status,'Guest is not at a completed-frame wait')
        self.assertIsNotNone(b.assets)
    def test_normal_wait_miss_preserves_genuine_error_until_good_read(self):
        b=self.bridge();b.last_error='Original S1 wait guard failed'
        b.record_wait(NotReady('Guest is not at a completed-frame wait'))
        self.assertEqual(b.last_error,'Original S1 wait guard failed')
    def test_partial_hud_descriptor_matches_frontend_contract(self):
        profile=json.loads((Path(__file__).resolve().parent.parent/'hud-profile.json').read_text())
        self.assertFalse(profile['complete']);self.assertTrue(profile['primary_hud_validated'])
        self.assertTrue(profile['missing']);self.assertEqual(profile['required_original_hud_mode'],2)
        for r in profile['rects']:
            self.assertIn(r['anchor'],{'left','right','center'})
            self.assertGreater(r['width'],0);self.assertGreater(r['height'],0)
            self.assertGreaterEqual(r['x'],0);self.assertGreaterEqual(r['y'],0)
            self.assertLessEqual(r['x']+r['width'],640);self.assertLessEqual(r['y']+r['height'],480)


if __name__=='__main__':unittest.main()
