import pathlib
import shutil
import subprocess
import tempfile
import unittest


PORT = pathlib.Path(__file__).resolve().parents[1] / "ports" / "qvac-fabric"


@unittest.skipUnless(shutil.which("cmake"), "CMake required")
class SparkProvisioning(unittest.TestCase):
    def run_configuration(self, cuda, jetson, linux, architecture, expected):
        with tempfile.TemporaryDirectory() as directory:
            script = pathlib.Path(directory) / "test.cmake"
            script.write_text('''
cmake_minimum_required(VERSION 3.25)
function(vcpkg_from_github)
    cmake_parse_arguments(source "" "OUT_SOURCE_PATH;REPO;REF;SHA512" "" ${ARGN})
    string(LENGTH "${source_REF}" revision_length)
    string(LENGTH "${source_SHA512}" checksum_length)
    if(NOT revision_length EQUAL 40 OR NOT checksum_length EQUAL 128)
        message(FATAL_ERROR "Dependency must have an immutable revision and checksum")
    endif()
    set(${source_OUT_SOURCE_PATH} "/fixture/${source_REPO}" PARENT_SCOPE)
endfunction()
set(PLATFORM_OPTIONS existing-option)
include("${PORT}/spark-attention.cmake")
if(EXPECTED)
    set(expected_options existing-option -DGGML_CUDA_H3_FLASH_ATTN=ON
        -DFETCHCONTENT_SOURCE_DIR_GGML_SPARK_FLASH=/fixture/Dao-AILab/flash-attention
        -DFETCHCONTENT_SOURCE_DIR_GGML_SPARK_CUTLASS=/fixture/NVIDIA/cutlass)
    if(NOT PLATFORM_OPTIONS STREQUAL expected_options)
        message(FATAL_ERROR "Unexpected Spark options: ${PLATFORM_OPTIONS}")
    endif()
else()
    if(NOT PLATFORM_OPTIONS STREQUAL "existing-option" OR
       DEFINED SPARK_FLASH_SOURCE_PATH OR DEFINED SPARK_CUTLASS_SOURCE_PATH)
        message(FATAL_ERROR "Spark dependencies provisioned for unsupported configuration")
    endif()
endif()
''')
            result = subprocess.run([
                "cmake", "-DPORT=" + str(PORT),
                "-DBUILD_CUDA_BACKEND=" + cuda,
                "-DBUILD_CUDA_JETSON_BACKEND=" + jetson,
                "-DVCPKG_TARGET_IS_LINUX=" + linux,
                "-DVCPKG_TARGET_ARCHITECTURE=" + architecture,
                "-DEXPECTED=" + expected, "-P", str(script),
            ], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_linux_arm64_cuda(self):
        self.run_configuration("ON", "OFF", "ON", "arm64", "ON")

    def test_jetson(self):
        self.run_configuration("ON", "ON", "ON", "arm64", "OFF")

    def test_cpu_only(self):
        self.run_configuration("OFF", "OFF", "ON", "arm64", "OFF")

    def test_linux_x64(self):
        self.run_configuration("ON", "OFF", "ON", "x64", "OFF")

    def test_non_linux(self):
        self.run_configuration("ON", "OFF", "OFF", "arm64", "OFF")


@unittest.skipUnless(shutil.which("cmake"), "CMake required")
class SparkNotices(unittest.TestCase):
    def run_install(self, root, enabled):
        port = (PORT / "portfile.cmake").read_text()
        start = port.index("if(SPARK_FLASH_SOURCE_PATH)")
        end = port.index("if(BUILD_XDNA_BACKEND)", start)
        script = root / "install.cmake"
        script.write_text(
            'set(PORT qvac-fabric)\n'
            'set(QVAC_LICENSE_FILES original-license)\n' + port[start:end] +
            '\nfile(WRITE "${CURRENT_PACKAGES_DIR}/licenses.txt" "${QVAC_LICENSE_FILES}")\n'
        )
        return subprocess.run([
            "cmake", "-DCURRENT_PACKAGES_DIR=" + str(root),
            "-DSPARK_FLASH_SOURCE_PATH=" + ("flash" if enabled else ""),
            "-P", str(script),
        ], capture_output=True, text=True)

    def write_notices(self, root, names):
        source = root / "share/licenses/ggml"
        source.mkdir(parents=True)
        for name in names:
            (source / name).write_text(name + " license text")

    def test_creates_destination_and_retains_license_text(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            names = ["flash-attention.txt", "cutlass-spark.txt"]
            self.write_notices(root, names)
            result = self.run_install(root, True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.check_installed_notices(root, names)

    def check_installed_notices(self, root, names):
        licenses = (root / "licenses.txt").read_text().split(";")
        self.assertIn("original-license", licenses)
        for name in names:
            installed = root / "share/qvac-fabric" / name
            self.assertEqual(installed.read_text(), name + " license text")
            self.assertIn(str(installed), licenses)

    def test_removes_empty_license_directories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            self.write_notices(root, ["flash-attention.txt", "cutlass-spark.txt"])
            result = self.run_install(root, True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((root / "share/licenses").exists())

    def test_preserves_other_ggml_notices(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            self.write_notices(root, ["flash-attention.txt", "cutlass-spark.txt", "other.txt"])
            result = self.run_install(root, True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((root / "share/licenses/ggml/other.txt").read_text(),
                             "other.txt license text")

    def test_preserves_sibling_license_directories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            self.write_notices(root, ["flash-attention.txt", "cutlass-spark.txt"])
            sibling = root / "share/licenses/other"
            sibling.mkdir()
            (sibling / "LICENSE").write_text("other license")
            result = self.run_install(root, True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse((root / "share/licenses/ggml").exists())
            self.assertEqual((sibling / "LICENSE").read_text(), "other license")

    def test_missing_notice_fails_packaging(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            self.write_notices(root, ["flash-attention.txt"])
            result = self.run_install(root, True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("missing cutlass-spark.txt", result.stderr)

    def test_disabled_specialization_does_not_require_notices(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            result = self.run_install(root, False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual((root / "licenses.txt").read_text(), "original-license")


if __name__ == "__main__":
    unittest.main()
