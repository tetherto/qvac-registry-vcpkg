"""Exercise the qvac-fabric[speech] package fixups and its pkg-config link line."""

from pathlib import Path
import os
import shlex
import shutil
import subprocess
import tempfile
import unittest

PORT = Path(__file__).resolve().parents[1] / "ports" / "qvac-fabric"
FIXUPS = PORT / "qvac-speech-package-fixups.cmake"
CXX = os.environ.get("QVAC_TEST_CXX", shutil.which("clang++"))
CXX_FLAGS = shlex.split(os.environ.get("QVAC_TEST_CXXFLAGS", ""))
SPEECH_PREFIX = os.environ.get("QVAC_FABRIC_SPEECH_PREFIX")

SDK = "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
FRAMEWORKS = SDK + "/System/Library/Frameworks"
APPLE_TARGETS = (
    "set_target_properties(audiogen-cpp::audiogen-cpp PROPERTIES\n"
    '  INTERFACE_LINK_LIBRARIES "ggml::ggml;' + FRAMEWORKS + "/CoreML.framework;"
    "\\$<LINK_ONLY:" + FRAMEWORKS + '/Foundation.framework>"\n'
    ")\n"
)
RELOCATED_TARGETS = (
    "set_target_properties(audiogen-cpp::audiogen-cpp PROPERTIES\n"
    '  INTERFACE_LINK_LIBRARIES "ggml::ggml;-framework CoreML;'
    '\\$<LINK_ONLY:-framework Foundation>"\n'
    ")\n"
)

PKGCONFIG_HEADER = (
    "prefix=${pcfiledir}/../..\n"
    "libdir=${prefix}/lib\n"
    "includedir=${prefix}/include\n"
    "Name: NAME\n"
    "Version: 1.0.0\n"
)
UPSTREAM_WHISPER_LIBS = 'Libs: "-L${libdir}" -lggml -lggml-base -lwhisper\n'
PKGCONFIG_CFLAGS = 'Cflags: "-I${includedir}"\n'
SHARED_CORE_LIBS = "-lqvac-ggml-1 -lqvac-ggml-base-1"
PRIVATE_LIBS = "Libs.private: -framework CoreML -framework Foundation"

TTS_THREADS = "find_dependency(Threads)\n"
TTS_CONFIG = (
    "include(CMakeFindDependencyMacro)\n"
    "find_dependency(ggml CONFIG)\n"
    + TTS_THREADS
    + 'include("${CMAKE_CURRENT_LIST_DIR}/tts-cppTargets.cmake")\n'
)

SMOKE_SOURCES = {
    "whisper": (
        "#include <whisper/whisper.h>\n"
        "int main() { return whisper_print_system_info() == nullptr; }\n"
    ),
    "qvac-parakeet": (
        "#include <parakeet/cli.h>\n"
        "int main() { auto volatile entry = &parakeet_cli_main; return entry == nullptr; }\n"
    ),
}


def run_command(case, args, env=None, success=True):
    result = subprocess.run(args, text=True, capture_output=True, env=env)
    if success:
        case.assertEqual(result.returncode, 0, result.stdout + result.stderr)
    else:
        case.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
    return result.stdout


def run_fixup(case, root, call, success=True):
    script = root / "fixup.cmake"
    script.write_text('include("' + str(FIXUPS) + '")\n' + call + "\n")
    run_command(case, ["cmake", "-P", str(script)], success=success)


def write_pkgconfig(directory, name, libs):
    header = PKGCONFIG_HEADER.replace("NAME", name)
    (directory / (name + ".pc")).write_text(header + libs + PKGCONFIG_CFLAGS)


@unittest.skipUnless(shutil.which("cmake"), "cmake is required")
class SpeechPackageFixups(unittest.TestCase):
    def test_frameworks_link_by_name(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "share" / "audiogen-cpp"
            package.mkdir(parents=True)
            targets = package / "audiogen-cppTargets.cmake"
            targets.write_text(APPLE_TARGETS)
            run_fixup(self, root, 'qvac_relocate_speech_frameworks("' + str(root / "share") + '")')
            self.assertEqual(targets.read_text(), RELOCATED_TARGETS)

    def test_other_packages_keep_their_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "share" / "ggml"
            package.mkdir(parents=True)
            targets = package / "ggml-targets.cmake"
            targets.write_text(APPLE_TARGETS)
            run_fixup(self, root, 'qvac_relocate_speech_frameworks("' + str(root / "share") + '")')
            self.assertEqual(targets.read_text(), APPLE_TARGETS)

    def test_whisper_pkgconfig_takes_the_installed_ggml_link_line(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            parakeet_libs = 'Libs: "-L${libdir}" -lqvac-parakeet ' + SHARED_CORE_LIBS + "\n" + PRIVATE_LIBS + "\n"
            write_pkgconfig(root, "qvac-parakeet", parakeet_libs)
            write_pkgconfig(root, "whisper", UPSTREAM_WHISPER_LIBS)
            run_fixup(self, root, 'qvac_fix_speech_pkgconfig("' + str(root) + '")')
            whisper = (root / "whisper.pc").read_text()
            self.assertIn('Libs: "-L${libdir}" -lwhisper ' + SHARED_CORE_LIBS + "\n", whisper)
            self.assertIn(PRIVATE_LIBS + "\n", whisper)
            self.assertIn("Name: whisper\n", whisper)
            self.assertIn(PKGCONFIG_CFLAGS, whisper)
            self.assertNotIn("-lggml ", whisper)

    def test_whisper_pkgconfig_names_the_installed_coreml_library(self):
        with tempfile.TemporaryDirectory() as directory:
            pkgconfig = Path(directory) / "lib" / "pkgconfig"
            pkgconfig.mkdir(parents=True)
            (pkgconfig.parent / "libwhisper.coreml.a").write_text("")
            write_pkgconfig(pkgconfig, "qvac-parakeet", 'Libs: "-L${libdir}" -lqvac-parakeet -lggml\n')
            write_pkgconfig(pkgconfig, "whisper", UPSTREAM_WHISPER_LIBS)
            run_fixup(self, Path(directory), 'qvac_fix_speech_pkgconfig("' + str(pkgconfig) + '")')
            whisper = (pkgconfig / "whisper.pc").read_text()
            self.assertIn('Libs: "-L${libdir}" -lwhisper -lwhisper.coreml -lggml\n', whisper)

    def test_whisper_pkgconfig_omits_an_absent_coreml_library(self):
        with tempfile.TemporaryDirectory() as directory:
            pkgconfig = Path(directory) / "lib" / "pkgconfig"
            pkgconfig.mkdir(parents=True)
            write_pkgconfig(pkgconfig, "qvac-parakeet", 'Libs: "-L${libdir}" -lqvac-parakeet -lggml\n')
            write_pkgconfig(pkgconfig, "whisper", UPSTREAM_WHISPER_LIBS)
            run_fixup(self, Path(directory), 'qvac_fix_speech_pkgconfig("' + str(pkgconfig) + '")')
            self.assertNotIn("whisper.coreml", (pkgconfig / "whisper.pc").read_text())

    def test_tts_config_finds_mecab(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / "tts-cppConfig.cmake"
            config.write_text(TTS_CONFIG)
            run_fixup(self, root, 'qvac_declare_tts_mecab_dependency("' + str(config) + '")')
            self.assertEqual(
                config.read_text(),
                TTS_CONFIG.replace(TTS_THREADS, TTS_THREADS + "find_dependency(mecab CONFIG)\n"))

    def test_tts_config_without_its_anchor_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / "tts-cppConfig.cmake"
            config.write_text("find_dependency(ggml CONFIG)\n")
            run_fixup(self, root, 'qvac_declare_tts_mecab_dependency("' + str(config) + '")', success=False)

    def test_missing_pkgconfig_directory_is_skipped(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            run_fixup(self, root, 'qvac_fix_speech_pkgconfig("' + str(root / "debug") + '")')


@unittest.skipUnless(
    CXX and SPEECH_PREFIX and shutil.which("pkg-config"),
    "Set QVAC_FABRIC_SPEECH_PREFIX to an installed qvac-fabric[speech] tree")
class SpeechPkgConfigLink(unittest.TestCase):
    def pkgconfig_flags(self, module):
        library_dir = Path(SPEECH_PREFIX) / "lib"
        env = dict(os.environ, PKG_CONFIG_PATH=str(library_dir / "pkgconfig"))
        flags = run_command(self, ["pkg-config", "--static", "--cflags", "--libs", module], env)
        return shlex.split(flags)

    def link_and_run(self, module):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "main.cpp"
            source.write_text(SMOKE_SOURCES[module])
            binary = root / "main"
            run_command(self, [CXX, *CXX_FLAGS, str(source), "-o", str(binary), *self.pkgconfig_flags(module)])
            env = dict(os.environ, LD_LIBRARY_PATH=str(Path(SPEECH_PREFIX) / "lib"))
            run_command(self, [str(binary)], env)

    def test_whisper_links(self):
        self.link_and_run("whisper")

    def test_parakeet_links(self):
        self.link_and_run("qvac-parakeet")


if __name__ == "__main__":
    unittest.main()
