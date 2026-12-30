#!/usr/bin/env python3
"""S2 profile/guard/protocol regressions; no network, game process or input events."""
from pathlib import Path
import base64,json,struct,sys,tempfile,unittest
from types import SimpleNamespace
from unittest.mock import patch,Mock
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).parent/'bridge'))
from guest_memory import SnapshotError
from live_bridge import Layout,PoseFeed,Session,LINK
from live_api import NotReady
from replay import camera_from_pose
SHA='e6c24c84650938f2baee5f4b571baa45bb09a93ba12dd24e3e1d2cefd9b6f3ec'
def metadata():return {'executable_sha256':SHA,'ram_size':16*1024*1024,'physical_ram_base':0,'pointer_bias':0,
 'objects':[{'index':2,'link_base':0x20000,'physical_base':0x1e1000,'virtual_size':0xd0ae0},
            {'index':6,'link_base':0x130000,'physical_base':0x2b2000,'virtual_size':0x74ee0}]}
class WaitRetryTests(unittest.TestCase):
 def fixture(self,age,*,atomic=True,wait_miss=True):
  session=Session.__new__(Session)
  session.last_pose=dict(status='race',camera={'id':1},sample_monotonic_ns=1_000_000_000-age)
  session.feed=SimpleNamespace(not_ready=0,api=SimpleNamespace(native_batch=atomic))
  def attempt():
   if wait_miss:session.feed.not_ready+=1
   raise NotReady("outside wait")
  session.feed.read=Mock(side_effect=attempt)
  return session
 @patch('live_bridge.now_ns',return_value=1_000_000_000)
 @patch('live_bridge.time.sleep')
 def test_one_fresh_atomic_read_after_two_missed_ticks(self,sleep,clock):
  session=self.fixture(41_000_000)
  miss=session.feed.read.side_effect
  fresh={'sample_monotonic_ns':1_003_500_000}
  def read():
   if not session.feed.not_ready:miss()
   return fresh
  session.feed.read.side_effect=read
  self.assertIs(session.read_pose(),fresh)
  sleep.assert_called_once_with(.0035)
  self.assertEqual(session.last_pose['sample_monotonic_ns'],959_000_000)
 @patch('live_bridge.now_ns',return_value=1_000_000_000)
 @patch('live_bridge.time.sleep')
 def test_event_timeout_does_not_start_another_blocking_read(self,sleep,clock):
  session=self.fixture(80_000_000)
  session.feed.api.frame_sync=True
  with self.assertRaises(NotReady):session.read_pose()
  self.assertTrue(session.wait_missed)
  session.feed.read.assert_called_once_with()
  sleep.assert_not_called()
  self.assertEqual(session.last_pose['sample_monotonic_ns'],920_000_000)
  session.feed.read=Mock(return_value=session.last_pose)
  session.read_pose()
  self.assertFalse(session.wait_missed)
 @patch('live_bridge.now_ns',return_value=1_000_000_000)
 @patch('live_bridge.time.sleep')
 def test_bounded_retry_keeps_pause_and_legacy_guards(self,sleep,clock):
  for session,attempts in [(self.fixture(80_000_000),2),(self.fixture(15_000_000),1),
                           (self.fixture(160_000_000),1),(self.fixture(80_000_000,atomic=False),1),
                           (self.fixture(80_000_000,wait_miss=False),1)]:
   with self.assertRaises(NotReady):session.read_pose()
   self.assertEqual(session.feed.read.call_count,attempts)
  sleep.assert_called_once_with(.0035)

class Guards(unittest.TestCase):
 def fixture(self,caller=0x50c6d):
  layout=Layout(metadata());feed=PoseFeed(None,layout);a=feed.address
  values={addr:bytes(size)for addr,size in feed.ranges()}
  values[a['helper']]=b'\x50\xa1'+struct.pack('<I',a['pending'])+bytes.fromhex('83f8027cf658c3')
  values[a['pending']]=struct.pack('<I',2);values[a['clocks']]=struct.pack('<2f',1,1.1)
  values[a['track']]=struct.pack('<4I',4,0,0,2);values[a['flags']]=struct.pack('<I',0x80)
  values[a['step']]=struct.pack('<f',.022);values[a['raw_step']]=struct.pack('<f',.02)
  info={'stack':{'data':base64.b64encode(struct.pack('<2I',0,layout.link(caller))).decode()}}
  class API:
   native_batch=True
   def batch(self,*args,**kwargs):return values,info
  feed.api=API();return feed,values
 def test_exact_s2_addresses_and_caller(self):
  self.assertEqual(LINK['flags'],0x151748);self.assertEqual(LINK['race_state'],0x13fac0)
  feed,_=self.fixture();value=feed.read();self.assertEqual(value['status'],'race');self.assertEqual(value['car_count'],4)
 def test_original_two_tick_wait_accepted_without_changing_simulation(self):
  feed,_=self.fixture();value=feed.read();self.assertAlmostEqual(value['timing']['raw_frame_step_seconds'],.02,places=6)
  self.assertAlmostEqual(value['timing']['smoothed_step_seconds'],.022,places=6)
 def test_rally_three_tick_guard_rejected(self):
  feed,values=self.fixture();values[feed.address['helper']]=values[feed.address['helper']].replace(bytes.fromhex('83f802'),bytes.fromhex('83f803'))
  with self.assertRaises(SnapshotError):feed.read()
 def test_wrong_relocated_counter_rejected(self):
  feed,values=self.fixture();raw=bytearray(values[feed.address['helper']]);struct.pack_into('<I',raw,2,feed.address['pending']+4);values[feed.address['helper']]=bytes(raw)
  with self.assertRaises(SnapshotError):feed.read()
 def test_menu_caller_classified_separately(self):
  feed,_=self.fixture(0x50bcb);self.assertEqual(feed.read()['status'],'menu')
 def test_attract_does_not_increment_real_race_clock_metrics(self):
  feed,values=self.fixture();feed.read();values[feed.address['clocks']]=struct.pack('<2f',1.02,1.122);feed.read()
  self.assertEqual(feed.unique_clocks,0);self.assertEqual(feed.active_race_ns,0)
 def test_rally_executable_profile_not_accepted(self):
  m=metadata();m['executable_sha256']='9eac6e12ab309389bdda019cfa695bfbbc791fbda1a4634464a444fce35165d1'
  with self.assertRaises(SnapshotError):Layout(m)
 def test_overlapping_or_outside_ram_maps_rejected(self):
  for value in (0x1e2000,0xffff00):
   m=metadata();m['objects'][1]['physical_base']=value
   with self.assertRaises(SnapshotError):Layout(m)
 def cached_fixture(self):
  feed,values=self.fixture();a=feed.address;owner=0x500000
  values[a['view']]=struct.pack('<I',owner)
  values[a['rows']]=struct.pack('<I',0x700000);values[a['models']]=struct.pack('<I',0x710000)
  feed.owner=owner;feed.camera_address=owner+0xa64;feed.epoch_key=(0,0,2,4,0x700000,0x710000)
  feed.cars=[{'id':'scene:0','model':10,'guest_address':0x600000}]
  for address,size in feed.ranges():values.setdefault(address,bytes(size))
  table=bytearray(values[a['scene']]);struct.pack_into('<I',table,12,0x600000);values[a['scene']]=bytes(table)
  values[0x600000]=struct.pack('<2I',10,0)+bytes(28)
  return feed,values
 def test_coherent_two_player_views_and_invalidations(self):
  feed,values=self.cached_fixture()
  other=0x520000
  feed.second_slot=feed.layout.link(0x1396cc+4,4)
  feed.second_owner=other
  feed.mirror=Mock()
  feed.mirror.ranges.return_value=[]
  feed.mirror._hidden.side_effect=lambda data,ptr:['scene:1'] if ptr==2 else ['scene:0']
  for addr,size in feed.ranges():values.setdefault(addr,bytes(size))
  values[feed.address['flags']]=struct.pack('<I',0x41)
  values[feed.second_slot]=struct.pack('<I',other)
  values[feed.owner+0x1c]=values[other+0x1c]=struct.pack('<I',400)
  for key,n in (('view_width',640),('view_height',198),('center_y',128)):
   values[feed.address[key]]=struct.pack('<I',n)
  values[feed.owner+0xadc]=struct.pack('<I',1)
  raw=bytearray(values[other+0xa64])
  struct.pack_into('<I4xI',raw,0xadc-0xa64,2,6)
  values[other+0xa64]=raw
  result=feed.read()
  self.assertAlmostEqual(result['camera']['projection']['height'],237.6)
  self.assertAlmostEqual(result['second_camera']['projection']['cy'],153.6)
  for key,n in (('view_width',320),('view_height',200),('view_height',400),('center_y',130)):
   with patch.dict(values,{feed.address[key]:struct.pack('<I',n)}):
    self.assertIsNone(feed.read()['camera'])
  self.assertEqual(result['second_camera']['hidden_instance_ids'],['scene:1'])
  for height in (0,70,200,401):
   values[other+0x1c]=struct.pack('<I',height)
   self.assertIsNone(feed.read()['camera'])
  values[other+0x1c]=struct.pack('<I',400)
  values[feed.owner+0xadc]=struct.pack('<I',2)
  self.assertIsNone(feed.read()['camera'])
  values[feed.second_slot]=struct.pack('<I',feed.owner)
  self.assertIsNone(feed.read()['camera'])
  self.assertIsNone(feed.second_owner)
 def test_cockpit_uses_car_height_even_after_main_view_restored(self):
  feed,values=self.cached_fixture()
  for key,value in (("flags",1),("view_width",640),("view_height",400),("center_y",260),("current_camera",feed.camera_address)):
   values[feed.address[key]]=struct.pack("<I",value)
  for mode,height,cy in ((6,266,206.4),(6,268,208.8),(2,266,312),(4,268,312)):
   values[feed.owner+0xAE4]=struct.pack("<I",mode)
   values[feed.owner+0x1C]=struct.pack("<I",height)
   self.assertAlmostEqual(feed.read()["camera"]["projection"]["cy"],cy)
  values[feed.owner+0xAE4]=struct.pack("<I",6)
  for height in (0,401):
   values[feed.owner+0x1C]=struct.pack("<I",height)
   with self.assertRaises(NotReady):feed.read()
 def test_same_key_pointer_model_and_billboard_replacements_retire_cache(self):
  for change in ('pointer','model','billboard'):
   with self.subTest(change=change):
    feed,values=self.cached_fixture();oldkey=feed.epoch_key
    if change=='pointer':
     table=bytearray(values[feed.address['scene']]);struct.pack_into('<I',table,12,0x600100);values[feed.address['scene']]=bytes(table)
    else:values[0x600000]=struct.pack('<2I',11 if change=='model'else 10,0x8000 if change=='billboard'else 0)+bytes(28)
    with self.assertRaises(NotReady):feed.read()
    self.assertEqual(feed.cache_generation,1);self.assertIsNone(feed.epoch_key);self.assertIsNone(feed.owner);self.assertIsNone(feed.camera_address);self.assertEqual(feed.cars,[])
    raw=feed.read();self.assertEqual(raw['scene_key'],oldkey);self.assertEqual(raw['cache_generation'],1);self.assertIsNone(raw['camera'])
    self.assertNotIn(0x600000,[address for address,size in feed.ranges()])
 def test_same_key_camera_owner_replacement_returns_new_generation(self):
  feed,values=self.cached_fixture();values[feed.address['view']]=struct.pack('<I',0x520000)
  raw=feed.read();self.assertEqual(raw['cache_generation'],1);self.assertIsNone(raw['camera']);self.assertEqual(feed.cars,[])
class Protocol(unittest.TestCase):
 def setUp(self):
  self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
  args=SimpleNamespace(base_url='http://127.0.0.1:1234',input=self.root/'input.json',state=self.root/'state.json',cache_root=self.root/'assets',extractor_dir=self.root/'extractor',hud_profile=Path(__file__).parent/'hud-profile.json',read_only=True)
  self.s=Session(args);self.s.race_epoch='world1';self.s.assets={'epoch':'world1','scene':str(self.root/'world/scene.json'),'cars':str(self.root/'cars/scene.json')};self.s.frame={'width':640,'height':480,'sequence':1,'capture_ns':1_000_000_000}
  self.pose={'status':'race','flags':0x80,'sample_monotonic_ns':1_000_000_000,'camera':camera_from_pose([1,2,3],[0,0,0]),'instances':[],'frame_clock_bits':'a','scene_key':(0,0,2,4),'camera_owner':0x300000}
 def tearDown(self):self.temp.cleanup()
 def test_honest_attract_mode_and_period_with_read_only_input(self):
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertEqual(v['mode'],'attract');self.assertEqual(v['status'],'attract');self.assertTrue(v['is_attract']);self.assertEqual(v['physics_period_ms'],20)
  self.assertEqual(v['input']['method'],'disabled-read-only-diagnostic');self.assertTrue(v['hud']['complete'])
 def test_real_race_hud_preserves_partial_validation_and_missing_items(self):
  self.pose['flags']=1
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertEqual(v['status'],'race');self.assertFalse(v['hud']['complete']);self.assertTrue(v['hud']['primary_hud_validated']);self.assertTrue(v['hud']['missing'])
 def test_fresh_camera_cannot_revive_old_exact_or_profile_hud(self):
  pose=dict(self.pose,flags=1,sample_monotonic_ns=1_990_000_000)
  with patch('live_bridge.now_ns',return_value=2_000_000_000):
   for overlay in (None,dict(self.s.frame)):
    self.s.overlay_metadata=overlay
    self.s.overlay_raw=b'overlay' if overlay else None
    state=self.s.state(pose)
    self.assertEqual(state['mode'],'framebuffer')
    self.assertNotIn('hud',state)
   self.s.frame.update(sequence=2,capture_ns=1_990_000_000)
   self.assertNotIn('hud',self.s.state(pose))
   self.s.overlay_metadata=dict(self.s.frame)
   with patch.object(self.s.hud_publisher,'publish',return_value={'complete':True}):
    self.assertTrue(self.s.state(pose)['hud']['complete'])
 def test_split_screen_profile_guard_falls_back(self):
  self.pose['flags']=0x41
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertNotIn('hud',v)
  self.assertEqual(v['mode'],'framebuffer')
 @patch('live_bridge.now_ns',return_value=1_020_000_000)
 def test_split_requires_two_fresh_overlays_and_no_mirror(self,clock):
  self.pose.update(flags=0x41,second_camera=dict(self.pose['camera']),mirror_enabled=True)
  self.s.overlay_metadata=dict(self.s.frame,complete=True,coverage_profile='screamer2-3dfx-original',
                               stride=2560,coverage_pixels=2)
  pixels=bytearray(2560*480)
  pixels[3]=255
  self.s.overlay_raw=bytes(pixels)
  self.assertEqual(self.s.state(self.pose)['mode'],'framebuffer')
  pixels[-1]=255
  self.s.overlay_raw=bytes(pixels)
  result=self.s.state(self.pose)
  self.assertEqual(result['mode'],'race')
  self.assertEqual(result['hud']['rects'],[])
  self.s.overlay_metadata['sequence']=2
  self.assertEqual(self.s.state(self.pose)['mode'],'framebuffer')
 def test_camera_mode_is_forwarded_without_changing_projection(self):
  self.pose['camera_mode']=6
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertEqual(v['camera_mode'],6);self.assertEqual(v['camera']['projection']['cy'],312)
 def test_hud_source_dimension_mismatch_not_published(self):
  self.s.frame['width']=800
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertNotIn('hud',v)
 def test_stale_attract_falls_back_to_original_framebuffer(self):
  with patch('live_bridge.now_ns',return_value=1_200_000_000):v=self.s.state(self.pose)
  self.assertEqual(v['status'],'paused');self.assertEqual(v['mode'],'framebuffer');self.assertFalse(v['assets_ready']);self.assertNotIn('hud',v)
 @patch('live_bridge.now_ns',return_value=1_185_000_000)
 def test_starved_pair_preserves_only_synchronized_race_identity(self,clock):
  pose=dict(self.pose,flags=1)
  self.assertNotIn('race_pose_expired',self.s.state(pose))
  self.s.wait_missed=True
  state=self.s.state(pose)
  self.assertTrue(state['race_pose_expired'])
  self.assertNotIn('camera_wait_missed',state)
  self.assertIsNone(state['assets'])
  self.assertNotIn('hud',state)
  for change in (dict(status='paused'),dict(status='menu'),dict(flags=0x80),dict(flags=0x41)):
   self.assertNotIn('race_pose_expired',self.s.state(dict(pose,**change)))
 @patch('live_bridge.now_ns',return_value=1_185_000_000)
 def test_recovered_camera_waits_only_for_an_expired_matching_display(self,clock):
  pose=dict(self.pose,flags=1,camera_mode=3,sample_monotonic_ns=1_175_000_000)
  self.s.api.frame_sync=True
  self.s.overlay_metadata=dict(self.s.frame,complete=True,coverage_profile='screamer2-3dfx-original')
  state=self.s.state(pose)
  self.assertTrue(state.get('display_wait_missed'))
  self.assertEqual((state['status'],state['mode']),('race','framebuffer'))
  self.assertEqual(state['sample_monotonic_ns'],pose['sample_monotonic_ns'])
  self.assertFalse(state['assets_ready'])
  self.assertIsNone(state['assets'])
  self.assertNotIn('hud',state)
  for change in (dict(status='menu'),dict(status='paused'),dict(flags=0x41),dict(flags=0x81),
                 dict(camera=None),dict(sample_monotonic_ns=1_000_000_000),
                 dict(sample_monotonic_ns=1_200_000_000)):
   self.assertNotIn('display_wait_missed',self.s.state(dict(pose,**change)))
  for key,value in [('stop',True),('race_epoch','other'),('assets',None),('sky_error','bad sky'),
                    ('last_error','read error'),('frame',None),('overlay_metadata',None)]:
   with patch.object(self.s,key,value):
    self.assertNotIn('display_wait_missed',self.s.state(pose))
  for change in (dict(sequence=2),dict(capture_ns=999_000_000),dict(complete=False),dict(coverage_profile='unknown')):
   with patch.dict(self.s.overlay_metadata,change):
    self.assertNotIn('display_wait_missed',self.s.state(pose))
  with patch.object(self.s.api,'frame_sync',False):
   self.assertNotIn('display_wait_missed',self.s.state(pose))
  self.s.frame.update(sequence=2,capture_ns=1_180_000_000)
  self.s.overlay_metadata.update(self.s.frame)
  self.s.overlay_raw=b'overlay'
  with patch.object(self.s.hud_publisher,'publish',return_value={'complete':True}):
   recovered=self.s.state(pose)
  self.assertNotIn('display_wait_missed',recovered)
  self.assertEqual(recovered['mode'],'race')
  self.assertTrue(recovered['hud']['complete'])
 @patch('live_bridge.now_ns',return_value=1_185_000_000)
 def test_only_confirmed_race_wait_with_fresh_display_can_hold(self,clock):
  pose=dict(self.pose,flags=1)
  self.s.frame.update(capture_ns=1_150_000_000)
  self.s.overlay_metadata=dict(self.s.frame,complete=True,coverage_profile='screamer2-3dfx-original')
  self.assertNotIn('camera_wait_missed',self.s.state(pose))
  self.s.wait_missed=True
  state=self.s.state(pose)
  self.assertTrue(state['camera_wait_missed'])
  self.assertEqual((state['status'],state['mode']),('paused','framebuffer'))
  self.assertEqual(state['sample_monotonic_ns'],1_000_000_000)
  self.assertIsNone(state['assets'])
  self.assertNotIn('hud',state)
  for changed in (dict(flags=0x80),dict(flags=0x41),dict(status='menu'),dict(camera=None)):
   self.assertNotIn('camera_wait_missed',self.s.state(dict(pose,**changed)))
  for key,value in [('stop',True),('assets',None),('race_epoch','other'),('sky_error','bad sky'),
                    ('overlay_metadata',None),('last_error','read error')]:
   with patch.object(self.s,key,value):
    self.assertNotIn('camera_wait_missed',self.s.state(pose))
  for change in (dict(sequence=2),dict(complete=False),dict(coverage_profile='unknown')):
   with patch.dict(self.s.overlay_metadata,change):
    self.assertNotIn('camera_wait_missed',self.s.state(pose))
 @patch('live_bridge.now_ns',return_value=1_160_000_000)
 def test_long_wait_refreshes_display_before_publication(self,clock):
  self.s.args.frame_hz=30
  pose=dict(self.pose,flags=1,sample_monotonic_ns=1_156_000_000)
  self.assertEqual(self.s.state(pose)['mode'],'framebuffer')
  fresh=dict(self.s.frame,sequence=2,capture_ns=1_150_000_000)
  with patch('live_bridge.paired_display',return_value=(b'pixels',fresh,None,None)) as request:
   self.s.refresh_after_wait()
   self.s.refresh_after_wait()
   request.assert_called_once()
  self.assertEqual(self.s.state(pose)['mode'],'race')
  self.assertEqual(self.s.frame['sequence'],2)
 def test_duplicate_frame_retains_original_pose_time(self):
  self.s.retain_pose(self.pose);self.assertFalse(self.s.retain_pose(dict(self.pose,sample_monotonic_ns=1_010_000_000)))
  self.assertEqual(self.s.last_pose['sample_monotonic_ns'],1_000_000_000);self.assertEqual(self.s.pose_sequence,1)
 @patch('live_bridge.now_ns',return_value=1_020_000_000)
 def test_skipped_swaps_do_not_overwrite_published_mirror_or_hud(self,clock):
  self.s.args.frame_hz=30
  self.pose.update(flags=1,camera_mode=2,mirror_enabled=True)
  def pair(sequence):
   frame=dict(self.s.frame,sequence=sequence,stride=2560)
   overlay=dict(frame,complete=True,coverage_profile='screamer2-3dfx-original')
   pixels=bytes([sequence,0,0,255])*(640*480)
   return pixels,frame,pixels,overlay
  paths=[]
  with patch('live_bridge.paired_display',side_effect=[pair(i) for i in (3,7,11,15,19)]):
   for seq in (3,7,11,15,19):
    self.s.poll_frame(seq)
    state=self.s.state(self.pose)
    frame=Path(state['framebuffer']['path'])
    layer=Path(state['hud']['layers'][0]['path'])
    paths.append((frame,layer))
    for expected,files in zip(range(seq,0,-4),reversed(paths[-4:])):
     for path in files:
      with path.open('rb') as data:self.assertEqual(data.read(1),bytes([expected]))
  self.assertEqual(len(set(paths)),4)
 @patch('live_bridge.now_ns',return_value=1_040_000_000)
 def test_camera_cut_cannot_reuse_previous_dashboard(self,clock):
  self.pose.update(flags=1,camera_mode=2,mirror_enabled=False)
  self.s.retain_pose(self.pose)
  self.assertEqual(self.s.state()['mode'],'race')
  cockpit=dict(self.pose,camera_mode=6,sample_monotonic_ns=1_020_000_000)
  self.s.retain_pose(cockpit)
  self.assertEqual(self.s.state()['mode'],'framebuffer')
  self.assertNotIn('hud',self.s.state())
  # A delayed swap from before the cut can have a new sequence number.
  self.s.frame.update(sequence=2,capture_ns=1_019_000_000)
  self.assertEqual(self.s.state()['mode'],'framebuffer')
  self.s.retain_pose(dict(cockpit,frame_clock_bits='b',sample_monotonic_ns=1_035_000_000))
  self.s.frame.update(sequence=3,capture_ns=1_025_000_000)
  self.assertEqual(self.s.state()['mode'],'race')
  self.assertEqual(self.s.state()['camera_mode'],6)
 @patch('live_bridge.now_ns',return_value=1_040_000_000)
 def test_mirror_toggle_repolls_once_even_if_display_is_fresh(self,clock):
  self.s.args.frame_hz=30
  self.pose.update(flags=1,camera_mode=2,mirror_enabled=False)
  self.s.retain_pose(self.pose)
  self.s.retain_pose(dict(self.pose,mirror_enabled=True,sample_monotonic_ns=1_020_000_000))
  self.s.last_frame_poll=10
  fresh=dict(self.s.frame,sequence=2,capture_ns=1_035_000_000)
  with patch('live_bridge.time.monotonic',return_value=10.002),patch('live_bridge.paired_display',return_value=(b'pixels',fresh,None,None)) as request:
   self.s.refresh_after_wait()
   self.s.refresh_after_wait()
   request.assert_called_once()
  self.assertEqual(self.s.state()['mode'],'race')
 @patch('live_bridge.now_ns',return_value=1_040_000_000)
 def test_lower_view_cut_blocks_both_halves_but_motion_does_not(self,clock):
  self.pose.update(flags=0x41,camera_mode=2,second_camera=dict(self.pose['camera'],camera_mode=2))
  self.s.overlay_metadata=dict(self.s.frame,complete=True,coverage_profile='screamer2-3dfx-original',
                               stride=2560,coverage_pixels=2)
  pixels=bytearray(2560*480)
  pixels[3]=pixels[-1]=255
  self.s.overlay_raw=bytes(pixels)
  self.s.retain_pose(self.pose)
  lower=dict(self.pose['second_camera'],position=[10,20,30])
  self.s.retain_pose(dict(self.pose,second_camera=lower,sample_monotonic_ns=1_010_000_000))
  self.assertEqual(self.s.state()['mode'],'race')
  self.s.retain_pose(dict(self.pose,second_camera=dict(lower,camera_mode=4),sample_monotonic_ns=1_020_000_000))
  self.assertEqual(self.s.state()['mode'],'framebuffer')
  self.assertIsNone(self.s.state()['second_camera'])
  self.s.frame.update(sequence=2,capture_ns=1_025_000_000)
  self.s.overlay_metadata.update(self.s.frame)
  self.assertEqual(self.s.state()['mode'],'race')
 def test_canonical_asset_paths_preserved(self):
  with patch('live_bridge.now_ns',return_value=1_020_000_000):v=self.s.state(self.pose)
  self.assertEqual(v['assets']['world_scene'],self.s.assets['scene']);self.assertEqual(v['assets']['cars_scene'],self.s.assets['cars'])
 def prepare_recovery(self):
  self.pose['cache_generation']=0
  self.s.scene_key=self.pose['scene_key'];self.s.scene_generation=0;self.s.previous_phase='race';self.s.previous_attract=True
  self.s.feed=SimpleNamespace(epoch_key=self.pose['scene_key'],capture_race=Mock(return_value=SimpleNamespace(data=b'newcapture',metadata={})))
  self.s.jobs.current={'epoch':'world1'}
  def started(epoch,*unused):self.s.jobs.current={'epoch':epoch}
  self.s.jobs.start=Mock(side_effect=started);self.s.jobs.poll=Mock(return_value=None)
 def test_same_key_invalidated_generation_starts_a_new_epoch_and_capture(self):
  self.prepare_recovery();self.pose['cache_generation']=1;self.s.feed.epoch_key=None
  self.s.handle_pose(self.pose,1)
  self.assertNotEqual(self.s.race_epoch,'world1');self.assertEqual(self.s.scene_generation,1)
  self.s.feed.capture_race.assert_called_once_with(self.pose);self.s.jobs.start.assert_called_once();self.assertFalse(self.s.capture_pending)
 def test_same_key_phase_capture_survives_250ms_throttle(self):
  self.prepare_recovery();self.s.previous_phase='menu';self.s.last_capture_try=1
  self.s.handle_pose(self.pose,1.1);new_epoch=self.s.race_epoch
  self.assertTrue(self.s.capture_pending);self.assertEqual(self.s.previous_phase,'race');self.s.feed.capture_race.assert_not_called()
  self.s.handle_pose(self.pose,1.4)
  self.assertEqual(self.s.race_epoch,new_epoch);self.s.feed.capture_race.assert_called_once();self.assertFalse(self.s.capture_pending)
 def test_capture_wait_miss_retries_without_churning_epoch(self):
  self.prepare_recovery();self.s.previous_phase='menu'
  memory=SimpleNamespace(data=b'capture',metadata={});self.s.feed.capture_race.side_effect=[NotReady('wait miss'),memory]
  with self.assertRaises(NotReady):self.s.handle_pose(self.pose,1)
  epoch=self.s.race_epoch;self.assertTrue(self.s.capture_pending);self.assertEqual(self.s.previous_phase,'race')
  self.s.handle_pose(self.pose,1.4)
  self.assertEqual(self.s.race_epoch,epoch);self.assertEqual(self.s.feed.capture_race.call_count,2);self.assertFalse(self.s.capture_pending)
 def test_first_camera_published_after_scene_and_sky_preparation(self):
  self.prepare_recovery()
  self.s.previous_attract=False
  self.s.assets=None
  self.s.jobs.poll.return_value={'epoch':'world1'}
  with patch.object(self.s,'sky_asset') as sky:
   self.s.handle_pose(self.pose,1)
   self.assertIsNone(self.s.assets)
   self.s.handle_pose(dict(self.pose,frame_clock_bits='b',sample_monotonic_ns=1_120_000_000),1.12)
   self.assertEqual(self.s.assets,{'epoch':'world1'})
   self.assertEqual(self.s.last_pose['sample_monotonic_ns'],1_120_000_000)
   sky.assert_called_once_with(self.pose)
if __name__=='__main__':unittest.main(verbosity=2)
