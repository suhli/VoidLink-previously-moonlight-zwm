import importlib.util
import pathlib
import tempfile
import unittest

SCRIPT_PATH = pathlib.Path(__file__).resolve().parent.parent / "check-logging-policy.py"
spec = importlib.util.spec_from_file_location("check_logging_policy", SCRIPT_PATH)
policy = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(policy)


class TestLoggingPolicyChecker(unittest.TestCase):
    def test_detects_debug_gated_logger_header(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            header = root / "VoidLink" / "Utility" / "Logger.h"
            header.parent.mkdir(parents=True)
            header.write_text("#ifdef DEBUG\n#define Log(lvl, ...) do {} while(0)\n#endif\n", encoding="utf-8")
            errs = policy.check_logger_header(root)
            self.assertTrue(any("#ifdef DEBUG" in e for e in errs))

    def test_detects_invalid_and_duplicate_log_categories(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            core = root / "VoidLink" / "Diagnostics" / "Core" / "LogCoreTypes.swift"
            core.parent.mkdir(parents=True)
            core.write_text(
                'struct LogCategory {\n'
                '    static let badName: LogCategory = "Bad.Upper"\n'
                '    static let dupA: LogCategory = "input.touch"\n'
                '    static let dupB: LogCategory = "input.touch"\n'
                '}\n',
                encoding="utf-8",
            )
            errs = policy.check_log_categories(root)
            self.assertTrue(any("Invalid LogCategory" in e for e in errs))
            self.assertTrue(any("Duplicate LogCategory" in e for e in errs))

    def test_detects_raw_print_and_nslog_in_governed_dirs_but_ignores_comments(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            swift_file = root / "VoidLink" / "LayoutEditor" / "Sample.swift"
            swift_file.parent.mkdir(parents=True)
            swift_file.write_text(
                "// print(\"commented out is fine\")\n"
                "/* NSLog(@\"block comment is fine\") */\n"
                "func f() { print(\"bad\") }\n",
                encoding="utf-8",
            )
            errs = policy.check_governed_sources(root)
            self.assertEqual(len(errs), 1)
            self.assertIn("Sample.swift:3", errs[0])

    def test_detects_plaintext_pin_regression(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            pair = root / "VoidLink" / "Network" / "PairManager.m"
            pair.parent.mkdir(parents=True)
            pair.write_text('Log(LOG_I, @"PIN: %@, salt %@", PIN, salt);\n', encoding="utf-8")
            errs = policy.check_privacy_regressions(root)
            self.assertEqual(len(errs), 1)


if __name__ == "__main__":
    unittest.main()
