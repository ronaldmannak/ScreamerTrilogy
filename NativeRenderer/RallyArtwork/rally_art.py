# SPDX-License-Identifier: GPL-3.0-only
"""Reviewed public source art only. This table is shared by CI and app packaging."""

PUBLIC_ART = {
    'alpine.png': 'be74bbc3c0c521c905e2b466cbe7e5b5a2e7a4b4e0ac63389d99d15beff60c36',
    'badlands.png': '97c303173f799ca31d3c2f58c70a40b578eb96bdd706d7213d73d258f674e6b3',
    'courtyard.png': '13833ef04026455a7ee77e424d59fcef6d95cb576a04a6492cbcf68b436d2347',
    'downs.png': '70e8d26551ae67d3f980f00df695de0b6a518ccfe5fa3f0d2af14f7b80f1ba4a',
    'floodlights.png': 'e2b44fdba5524ab85a1c8c9ebf532f9f8c717ff9ce741fe5b9ad5293811e692e',
    'gravel.png': '57d16c1c7c3b67860fe91767a0e0a4cf1ffa8475b83d0e4c18c10fdef1c7a231',
    'hillside.png': '78812211005448ae85b0048c04ff9a87c563e1402afe38b9d2c7f0c2425f5d7c',
    'hinterland.png': '2d5e24d4e26425cbbc008f7812e2196e038308d0a279f14cd68c0673116a6661',
    'interior.png': '655dccef8139f684a229497ab16d93a7169665828f53540e5ccccad85eae53b5',
    'karst.png': '7ffa6ba16ca3be68559a239fd95cad3d3d4ba7cb46c4bd8f61c1ef373f3f1a9c',
    'lowlands.png': 'fac7dc5e96c95a855457425d974d4239f7a80f22a94a1b858f9ddf0437bdf9d3',
    'mesas.png': '5778a2da631fc3b0e4e11f64370ae229f817d7d828fcbf0f72911bcb9b323bda',
    'moonlight.png': '7176bb2af9ec6163fec08978a5761d0862fb782b9bf952918fc2d2d422ce8722',
    'outdoors.png': 'f3ea93458ace6b600f167db7f23e00f9982e4303001156b2919bf75cffa8ab7b',
    'rockies.png': '6e2d72edb35a6ddf4e548c9b84299689f32b8241b5da0a8924beeb039a67918e',
    'spectators.png': '454862eaaae955c0bcc9c089186aa5467859ad8650503c86de348d63ee587793',
    'verge.png': '09eea4efb9a67ced729d96fb569d4217ecb10b58025308e109f0516ecc0e1a71',
    'woodland.png': '917995de3340d1ed337ae428f88a2ee740d8fbbc2329c1b0770d55a300e80c9d',
    'woodlands.png': 'f793001ee2f27fc31d9c7ff03af3f5b310e86bf19cc080efc88cb699abf63551',
}

# Neutral materials only. The first two games supply their own skies and liveries.
ROAD_ART = {name: PUBLIC_ART[name] for name in (
    'gravel.png', 'verge.png', 'interior.png', 'woodlands.png', 'hinterland.png', 'badlands.png')}
