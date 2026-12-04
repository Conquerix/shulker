"""Small source checks; merged NixOS policy is checked in checks/aegis-access.nix."""
import base64
import json
from pathlib import Path
import struct
import subprocess
import sys
import unittest

ROOT = Path(sys.argv.pop(1)).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
MODULE = ROOT / "system/modules/nixos/core/aegis.nix"


def reachable_nodes(lock):
    nodes, root = lock["nodes"], lock["root"]

    def resolve(edge, stack=()):
        if isinstance(edge, str):
            if edge not in nodes:
                raise ValueError("dangling lock node")
            return edge
        node = root
        for name in edge:
            step = (node, name)
            if step in stack:
                raise ValueError("cyclic follows")
            node = resolve(nodes[node]["inputs"][name], stack + (step,))
        return node

    seen, pending = set(), [root]
    while pending:
        node = resolve(pending.pop())
        if node not in seen:
            seen.add(node)
            pending.extend(resolve(edge) for edge in nodes[node].get("inputs", {}).values())
    return seen


class DeclarativeAegisTests(unittest.TestCase):
    def test_only_declarations_no_production_migration_code(self):
        for path in (MODULE, ROOT / "system/hosts/nixos/shulker-old/retired-identity.nix",
                     ROOT / "system/hosts/nixos/shulker-old/retained-state.nix"):
            source = path.read_text()
            self.assertNotRegex(source, r"activationScripts|writeShell|system\.build|usermod|groupmod|python3")
        self.assertFalse(MODULE.with_name("aegis-identity-guard.py").exists())
        self.assertFalse(MODULE.with_name("aegis-legacy-migration.py").exists())
        self.assertNotIn("aegis-retire", (ROOT / "scripts/shulker-rebuild.sh").read_text())
        source = MODULE.read_text()
        self.assertIn("config = lib.mkIf cfg.enable", source)
        self.assertIn("users.users.aegis =", source)
        self.assertIn("users.groups.aegis.gid = cfg.gid", source)
        self.assertIn('hashedPassword = "!"', source)
        self.assertIn('options = [ "NOPASSWD" ]', source)

    def test_public_key_wire_format_and_fingerprint(self):
        path = ROOT / "system/keys/aegis.pub"
        lines = path.read_text().splitlines()
        self.assertEqual(len(lines), 1)
        kind, blob, *_ = lines[0].split()
        self.assertEqual(kind, "ssh-ed25519")
        wire = base64.b64decode(blob, validate=True)
        size = struct.unpack(">I", wire[:4])[0]
        self.assertEqual(wire[4:4 + size], b"ssh-ed25519")
        self.assertEqual(struct.unpack(">I", wire[4 + size:8 + size])[0], 32)
        self.assertEqual(len(wire), 8 + size + 32)
        result = subprocess.run(["ssh-keygen", "-E", "sha256", "-lf", str(path)],
                                check=True, text=True, capture_output=True)
        self.assertIn("ED25519", result.stdout)
        self.assertNotIn("PRIVATE KEY", lines[0])

    def test_no_openclaw_source_or_unreachable_lock_nodes(self):
        self.assertFalse((ROOT / "system/modules/nixos/services/openclaw").exists())
        self.assertNotIn("openclaw", (ROOT / "flake.nix").read_text())
        lock = json.loads((ROOT / "flake.lock").read_text())
        self.assertEqual(reachable_nodes(lock), set(lock["nodes"]))

    def test_retained_state_has_no_mount_or_cleanup(self):
        source = (ROOT / "system/hosts/nixos/shulker-old/retained-state.nix").read_text()
        self.assertIn('[ "/nix/persist/var/lib/aegis" ]', source)
        self.assertNotRegex(source, r"fileSystems|tmpfiles|activationScripts|createHome")
        retired = (ROOT / "system/hosts/nixos/shulker-old/retired-identity.nix").read_text()
        for setting in ("uid = 976;", "gid = 973;", "createHome = false;", 'hashedPassword = "!";'):
            self.assertIn(setting, retired)

    def test_two_generation_instructions_and_platform_boundary(self):
        doc = (ROOT / "docs/wiki/operations/security-and-recovery.md").read_text()
        self.assertIn("aegis-retirement", doc)
        self.assertIn("aegis-final", doc)
        self.assertIn("Do not skip", doc)
        flake = (ROOT / "flake.nix").read_text()
        nixos, darwin = flake.split("darwinConfigurations =", 1)
        self.assertIn("(import ./system/modules/nixos)", nixos)
        self.assertNotIn("(import ./system/modules/nixos)", darwin.split("packages =", 1)[0])
        self.assertFalse((ROOT / "system/users/aegis").exists())


if __name__ == "__main__":
    unittest.main()
