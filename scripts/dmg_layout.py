"""Write Finder's icon view on the mounted Asky installer without opening a window."""
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias, Bookmark


# Centers in points on the 660 x 484 artwork, independent of display scale.
POSITIONS = {'Asky.app': (330, 101), 'Applications': (330, 359)}


def write_layout(mount: Path):
    # Both references must point to the image's copy, not the staging directory.
    background = str(mount / '.background/background.tiff')
    window = {
        # Finder includes the title and tab bars (68 pt) in the window height.
        'WindowBounds': '{{160, 120}, {660, 552}}',
        'ShowToolbar': False, 'ShowStatusBar': False, 'ShowPathbar': False,
        'ShowTabView': False, 'ShowSidebar': False, 'ContainerShowSidebar': False,
        'PreviewPaneVisibility': False,
    }
    icons = {
        'viewOptionsVersion': 1, 'arrangeBy': 'none',
        # Finder can discard the entire icon view without RGB, even for a picture.
        'backgroundColorRed': 1.0, 'backgroundColorGreen': 1.0, 'backgroundColorBlue': 1.0,
        'backgroundType': 2, 'backgroundImageAlias': Alias.for_file(background).to_bytes(),
        'iconSize': 104.0, 'textSize': 13.0, 'labelOnBottom': True,
        'showItemInfo': False, 'showIconPreview': True,
        'scrollPositionX': 0.0, 'scrollPositionY': 0.0,
        'gridOffsetX': 0.0, 'gridOffsetY': 0.0, 'gridSpacing': 100.0,
    }
    path = str(mount / '.DS_Store')
    with DSStore.open(path, 'w+') as store:
        store['.']['vSrn'] = ('long', 1)
        store['.']['icvl'] = ('type', b'icnv')
        store['.']['bwsp'] = window
        store['.']['icvp'] = icons
        store['.']['pBBk'] = Bookmark.for_file(background)
        for name, center in POSITIONS.items():
            store[name]['Iloc'] = center

    with DSStore.open(path, 'r') as store:
        if store['.']['icvp'] != icons or store['.']['bwsp'] != window:
            raise RuntimeError('DMG background or view settings did not persist')
        for name, center in POSITIONS.items():
            if store[name]['Iloc'] != center:
                raise RuntimeError(f'Incorrect DMG position for {name}')
