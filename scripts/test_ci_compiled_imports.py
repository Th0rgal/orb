import unittest

from ci_compiled_imports import audit, shadow


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.main = "lean/OrbCore/OrbCore/Main.lean"
        self.files = {self.main: (["Orb.A"], []), "lean/Orb/A.lean": ([], [])}
        self.roots = {"orb-core": self.main}
        self.imports = {"OrbCore.Main": ["Init", "Orb.A"], "Orb.A": []}

    def check(self):
        return audit(self.files, self.roots, self.imports, False)

    def test_exact(self):
        self.assertEqual(self.check(), ({"orb-core": ["Orb.A", "OrbCore.Main"]}, []))

    def test_omitted_edge(self):
        self.files[self.main] = ([], [])
        closures, issues = self.check()
        self.assertIn("Orb.A", closures["orb-core"])
        self.assertEqual(issues, ["omitted import OrbCore.Main -> Orb.A"])

    def test_missing_transitive_artifact(self):
        del self.imports["Orb.A"]
        self.assertEqual(self.check()[1], ["missing compiled module Orb.A"])

    def test_overprediction(self):
        self.imports["OrbCore.Main"] = ["Init"]
        self.assertEqual(self.check()[1], ["unconfirmed source import OrbCore.Main -> Orb.A"])

    def test_unknown(self):
        self.imports["Orb.A"].append("Other.Data")
        self.assertEqual(self.check()[1], ["unknown import Orb.A -> Other.Data"])

    def test_desktop_requires_own_root(self):
        self.assertEqual(audit(self.files, self.roots, self.imports, True)[1],
                         ["empty target inventory"])
        self.roots[shadow.DESKTOP] = self.main
        self.assertEqual(audit(self.files, self.roots, self.imports, True)[0],
                         {shadow.DESKTOP: ["Orb.A", "OrbCore.Main"]})


if __name__ == "__main__":
    unittest.main()
