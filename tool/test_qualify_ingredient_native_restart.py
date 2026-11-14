"""Read-only guard tests: never launch or signal a native application."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location(
    'native_restart', Path(__file__).with_name('qualify_ingredient_native_restart.py'))
HARNESS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(HARNESS)


class NativeRestartGuardsTest(unittest.TestCase):
    def setUp(self):
        self.fixture = tempfile.TemporaryDirectory(prefix='restaurants-native-guard-test-')
        self.addCleanup(self.fixture.cleanup)
        self.root = Path(self.fixture.name).resolve()

    def test_boundary_modes_are_explicit_and_disjoint(self):
        self.assertEqual(HARNESS.select_boundaries(noncash=True), ('card_begun', 'card_recorded', 'card_ack', 'due_begun', 'due_recorded', 'due_ack'))
        self.assertEqual(len(HARNESS.select_boundaries(cashier=True, recovery_off=True)), 3)
        self.assertEqual(len(HARNESS.select_boundaries(table=True, recovery_off=True)), 4)
        for params in ({'noncash': True, 'cashier': True}, {'noncash': True, 'recovery_off': True}, {'recovery_off': True}):
            with self.assertRaises(ValueError):
                HARNESS.select_boundaries(**params)

    def test_foreign_backend_is_explicit_and_disjoint(self):
        self.assertEqual(HARNESS.select_boundaries(foreign=True), ('foreign_card_recorded', 'foreign_whish_begun'))
        for mode in ('noncash', 'whish', 'cashier', 'table', 'recovery_off'):
            with self.assertRaises(ValueError):
                HARNESS.select_boundaries(foreign=True, **{mode: True})

    def test_activation_ui_is_exclusive(self):
        self.assertEqual(HARNESS.select_boundaries(activation_ui=True), ('mode_unpaid', 'mode_receipt'))
        for mode in ('foreign_ui', 'foreign', 'noncash', 'whish', 'cashier', 'table', 'recovery_off'):
            with self.assertRaises(ValueError):
                HARNESS.select_boundaries(activation_ui=True, **{mode: True})

    def test_foreign_ui_is_distinct_and_allows_off_recovery(self):
        expected = ('foreign_table_card_recorded', 'foreign_ui_whish_unpaid')
        self.assertEqual(HARNESS.select_boundaries(foreign_ui=True), expected)
        self.assertEqual(HARNESS.select_boundaries(foreign_ui=True, recovery_off=True), expected)
        for mode in ('foreign', 'noncash', 'whish', 'cashier', 'table'):
            with self.assertRaises(ValueError):
                HARNESS.select_boundaries(foreign_ui=True, **{mode: True})

    def test_foreign_ui_evidence_requires_settlement_and_kitchen_invariants(self):
        marker = dict(foreignSnapshotVerified=True, actualCashierUiVerified=True,
                      frozenRate=3, liveRate=9, paymentMethod='card', observedAmount=2,
                      orders=1, journalTerminal='reviewed', tableRemainingQuantity=1,
                      logicalKitchenUnchanged=True)
        HARNESS.validate_foreign_ui_marker(marker, 'foreign_table_card_recorded')
        for key in marker:
            bad = dict(marker)
            bad.pop(key)
            with self.assertRaises(RuntimeError):
                HARNESS.validate_foreign_ui_marker(bad, 'foreign_table_card_recorded')
        marker.update(paymentMethod='whish', observedAmount=4)
        HARNESS.validate_foreign_ui_marker(marker, 'foreign_ui_whish_unpaid')

    def test_whish_backend_is_explicit_and_disjoint(self):
        self.assertEqual(HARNESS.select_boundaries(whish=True), ('whish_begun', 'whish_recorded', 'whish_ack'))
        for flag in ('noncash', 'cashier', 'table', 'recovery_off'):
            with self.assertRaises(ValueError):
                HARNESS.select_boundaries(whish=True, **{flag: True})

    def test_relative_path_rejected(self):
        with self.assertRaises(ValueError):
            HARNESS.canonical('relative/path')

    def test_parent_traversal_rejected_even_when_target_exists(self):
        child = self.root / 'child'
        child.mkdir()
        with self.assertRaises(ValueError):
            HARNESS.canonical(str(child / '..'))

    def test_non_app_executable_rejected(self):
        ordinary_file = self.root / 'not-a-qa-app'
        ordinary_file.write_text('test fixture only; never executed')
        with self.assertRaises(ValueError):
            HARNESS.validate_executable(str(ordinary_file))

    def test_host_temp_cannot_replace_dedicated_qa_sandbox(self):
        with self.assertRaises(ValueError):
            HARNESS.validate_temp(str(self.root))

    def test_bundle_digest_detects_debug_kernel_change(self):
        kernel = self.root / 'kernel_blob.bin'
        kernel.write_bytes(b'first kernel')
        manifest, digest = HARNESS.bundle_manifest(self.root)
        self.assertEqual((manifest, digest), HARNESS.bundle_manifest(self.root))
        kernel.write_bytes(b'second kernel')
        self.assertNotEqual(digest, HARNESS.bundle_manifest(self.root)[1])

    def test_bundle_symlink_escape_rejected(self):
        (self.root / 'outside').symlink_to(self.root.parent)
        with self.assertRaises(ValueError):
            HARNESS.bundle_manifest(self.root)

    def test_bundle_records_internal_symlink_target(self):
        (self.root / 'real').write_bytes(b'content')
        (self.root / 'alias').symlink_to('real')
        manifest, _ = HARNESS.bundle_manifest(self.root)
        self.assertIn({'path': 'alias', 'type': 'symlink', 'target': 'real'}, manifest)


if __name__ == '__main__':
    unittest.main()
