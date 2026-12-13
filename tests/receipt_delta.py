"""Bridge the fixed UI-polish snapshot and the later receipt/cache changes.

Older projections still validate their original literal hunks. Only exact
versions of the files below can be projected back to the earlier snapshot.
"""
from functools import lru_cache
from hashlib import sha256
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
POLISH = '9e01f00'
RECEIPTS = 'ad627d5'

# These files have no predecessor in POLISH. Check the bytes without asking
# git for a path that did not exist in the historical tree.
ADDED = {
    'VDTBoundedRead.h': 'f56e40d404adb9f68b1943559759d2cdde106da2e8d15797971d87f71f3637ab',
    'VDTStateStore.h': '141712d7e4bbcc5ad5d64812f87b0ec805af5285aa6d585746d29fa466dafa33',
    'vedetteprefs/VDTCheckSummaryCell.h': 'c5843bacdd85782fdf9eb00c8589cfd19e5e3ff4ee3ac3e5ee2da13b2032f6a3',
    'vedetteprefs/VDTCheckSummaryCell.m': '45c405336573b2970f424ce236d1e7fefde89f3b4bc365d3d341db37285923cb',
    'vedetteprefs/VDTJetsamBandTitle.h': 'be2ca836f50c89aa4e16c24e68bfa75af712b5141a16b6a1bbec943566a5ad76',
    'vedetteprefs/VDTListDiskCache.m': '3caada945931bd02ccd599467dc8db39f0f01f214c97e810894f607b292a7f9a',
}
PINNED = {
    **ADDED,
    'VDTNiceRuntime.h': 'a46aca7493f39dcce7ca59229b9136966c9378c5640bf9e9d974b3c6d74a70ad',
    'VDTNiceRuntime.mm': '0aed0a0ebda5a1ad3f7ecfe7253c2dd902ed8a8b9415360f429785e6436faf5d',
    'VDTNiceShared.h': '7a01478f5d4821fe18898723c154e4f297b11aaa2d228c37af88b920b89f828d',
    'VDTNiceShared.mm': '38f54279270bf704e33a55e83b6444cf6aed5b6a3c05c01fbbc9e3962cfd5b3e',
    'VDTNiceStore.c': 'd75a30120fda7b32ef7ba233b8358cda844f494b86c423b5169d1d020c12444c',
    'VDTNiceStore.h': 'bc58ceb2029544dd0a49bb238496032f70a4bb17e3e12b26e3a70dd9a12e3867',
    'VDTResourceRuntime.mm': '242e59c28888a065c4074fa04a89fac542dab5d2cbdd33c4883d9d177842a78c',
    'VDTResourceShared.h': '87e994b5369dee84510f5834d3d33a6c3cb165f74b8eca55476fdd57a56a1b34',
    'VDTResourceShared.mm': 'bec17c7a7563b2d627750de2ecfcd5020a621e4621fdc9a6103ea5328301d32b',
    'Vedette.xm': '08d7487af50423311874a621095256834a997c36f190b2c1b4b8328b898a27ac',
    'nicectl/main.mm': 'eba45eb89b96aeaef7fa7bffb8a4a33cc6bd76786e04df02d79b3e030ec02760',
    'vedetteprefs/Resources/zh-Hans.lproj/Localizable.strings': '4a8852a63b7113c6fa63698aaeaf9592231be14e4972313a2ddb33e4c37cc497',
    'vedetteprefs/VDTCheckDetailsController.m': '796c67e089b349ed45e1c5aed5a175c7652745554a4ec3fb9826294f24f8b41d',
    'vedetteprefs/VDTCheckResultCell.m': 'd786c5516bbd3873ee5f2fe93367e7137ae60b5b44bd68f49f7f0daea6bf33b7',
    'vedetteprefs/VDTCheckResultModel.m': '95168053340d8e77409074aaedc89a4c8371cdd69b312f0a483246fd96166974',
    'vedetteprefs/VDTCheckResultReader.h': 'f6f673364116d726417a138fe2b2c82e245737eed7e8bb0d9691e7b67d06b1f7',
    'vedetteprefs/VDTCheckResultReader.m': '109ebe9cda3e4abd42d815c9753448dd0611ef380cc368af98eb867dc8de9157',
    'vedetteprefs/VDTCheckResultsPreferences.h': '60a315db4d1aaeb01f5fed07f2b25a7a6ad54629dd584b02e3350560bae6aae4',
    'vedetteprefs/VDTCheckResultsPreferences.m': '1f15fad5232670972b4485026716eccd1b1ad835fc484b2791edbc3ea47573bd',
    'vedetteprefs/VDTNicePreferences.m': 'f07cfae4c6707b86dd82c459c7f68cfe119f14e41e705bad5f55ea250fd567cf',
    'vedetteprefs/VDTProcessConfiguration.h': 'd4cbd30f5a383f19750b509507078c0cb5ec677794af7ce65aa2ec1c96bae0cf',
    'vedetteprefs/VDTProcessConfiguration.m': '49c1dbb06f3ac73eab002773b4282ad16a0bd34fe7fd66056023ef10cbe01d84',
}
COMMITTED = frozenset({
    'control', '.github/workflows/roothide-build.yml', 'ci/stage_release.py',
    'VDTJetsamPolicy.c', 'VDTJetsamPolicy.h', 'VDTNicePolicy.c', 'VDTNicePolicy.h',
    'VDTProcessManager.mm', 'VDTResourceRuntime.h', 'layout/DEBIAN/prerm', 'layout-rootless/DEBIAN/prerm',
    'vedetteprefs/Makefile', 'vedetteprefs/Resources/en.lproj/Localizable.strings',
    'vedetteprefs/ChoicyPreferences/CHPDaemonList.m', 'vedetteprefs/ChoicyPreferences/CHPDaemonListController.m',
    'vedetteprefs/ChoicyPreferences/CHPListController.m', 'vedetteprefs/VDTAboutListController.m',
    'vedetteprefs/VDTActionListController.m', 'vedetteprefs/VDTApplicationListSubcontrollerController.m',
    'vedetteprefs/VDTCheckDetailsController.h', 'vedetteprefs/VDTCheckFieldCell.m',
    'vedetteprefs/VDTCheckPresentation.m', 'vedetteprefs/VDTCheckResultCell.h',
    'vedetteprefs/VDTExtensionCatalog.h', 'vedetteprefs/VDTExtensionCatalog.m', 'vedetteprefs/VDTListPresentation.h',
    'vedetteprefs/VDTExtensionListController.m', 'vedetteprefs/VDTHeaderCell.h', 'vedetteprefs/VDTHeaderCell.m',
    'vedetteprefs/VDTListPresentation.m', 'vedetteprefs/VDTLocalization.h', 'vedetteprefs/VDTNiceValueListController.m',
    'vedetteprefs/VDTRootListController.m', 'vedetteprefs/VDTStyle.h', 'vedetteprefs/VDTStyle.m',
})


@lru_cache(maxsize=None)
def snapshot(revision, path):
    return subprocess.check_output(['git', 'show', revision + ':' + path], cwd=ROOT)


def before_receipts(path, source, *, strict=False):
    if path not in PINNED and path not in COMMITTED:
        return source
    if not isinstance(source, (str, bytes)):
        raise AssertionError('expected bytes or text: ' + path)
    data = source.encode() if isinstance(source, str) else source
    matches = (sha256(data).hexdigest() == PINNED[path] if path in PINNED
               else data == snapshot(RECEIPTS, path))
    if not matches:
        if strict:
            raise AssertionError('unexpected receipt snapshot: ' + path)
        return source  # Older layers must still accept or reject these bytes.
    if path in ADDED:
        return source
    previous = snapshot(POLISH, path)
    return previous.decode() if isinstance(source, str) else previous
