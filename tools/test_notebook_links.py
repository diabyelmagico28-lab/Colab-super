"""Check all native/Flutter notebook entry points use the same compact release."""
import re
import unittest
from pathlib import Path


class NotebookLinks(unittest.TestCase):
    def test_all_notebook_shortcuts_pin_one_compact_release(self):
        mobile = [Path('native/AppDelegate.swift'),
                  Path('android/app/src/main/kotlin/com/colabsuper/colab_super/MainActivity.kt')]
        colab = r'https://colab\.research\.google\.com/github/diabyelmagico28-lab/Colab-super/blob/([0-9a-f]{40})/notebooks/ColabSuper_Compact\.ipynb'
        kaggle = r'https://raw\.githubusercontent\.com/diabyelmagico28-lab/Colab-super/([0-9a-f]{40})/notebooks/KaggleSuper_Compact\.ipynb'
        owned = kaggle.replace('KaggleSuper_Compact', 'SelfHosted_QuickConnect')
        revisions=[]
        for path in mobile:
            source=path.read_text()
            for pattern in (colab,kaggle,owned):
                matches=re.findall(pattern,source)
                self.assertEqual(len(matches),1, str(path))
                revisions.extend(matches)
            self.assertNotIn('ColabSuper_Launcher.ipynb',source)
            self.assertNotIn('KaggleSuper_Launcher.ipynb',source)
        dart=Path('lib/features/sessions/presentation/server_controls.dart').read_text()
        revisions.extend(re.findall(kaggle,dart))
        revisions.extend(re.findall(kaggle.replace('KaggleSuper_Compact', 'KaggleSuper_CPU'),dart))
        self.assertEqual(len(revisions),8,'clipboard and native routes must both be covered')
        self.assertEqual(len(set(revisions)),1)
        self.assertNotIn('KaggleSuper_Launcher.ipynb',dart)
