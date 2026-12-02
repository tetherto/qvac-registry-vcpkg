"""Exercise diffusion's CUDA runtime linkage with real ELF modules, without nvcc."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


PORT = Path(__file__).resolve().parents[1] / "ports" / "ggml"
CXX = os.environ.get("QVAC_TEST_CXX", shutil.which("clang++"))
CC = os.environ.get("QVAC_TEST_CC", shutil.which("clang"))


@unittest.skipUnless(CXX and CC and shutil.which("cmake"), "Clang and CMake required")
class CudaRuntime(unittest.TestCase):
    def run_command(self, args, success=True):
        result = subprocess.run(args, text=True, capture_output=True)
        if success:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def check_module(self, module, success=True):
        return self.run_command([
            "cmake", "-DQVAC_CHECK_FILES=" + str(module),
            "-P", str(PORT / "qvac-check-cxx-runtime.cmake"),
        ], success=success)

    def test_private_runtime_includes_weak_pure_virtual(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "CMakeLists.txt").write_text(r'''
cmake_minimum_required(VERSION 3.25)
project(runtime_fixture LANGUAGES C CXX)
set(CMAKE_CXX_FLAGS "-stdlib=libc++")
set(CMAKE_MODULE_LINKER_FLAGS "-stdlib=libc++ -static-libstdc++")
include("${RUNTIME_HOOK}")
add_library(ggml-base STATIC base.cpp)
set_target_properties(ggml-base PROPERTIES POSITION_INDEPENDENT_CODE ON)
# Exercise the NVIDIA MODULE path using host C++ sources, without a toolkit.
set(CMAKE_CUDA_COMPILER_ID NVIDIA)
add_library(ggml-cuda MODULE cuda.cpp)
target_link_libraries(ggml-cuda PRIVATE ggml-base)
set_target_properties(ggml-cuda PROPERTIES OUTPUT_NAME qvac-diffusion-ggml-cuda)
''')
            (root / "base.cpp").write_text(
                '#include <string>\nextern "C" int ggml_probe(int n) { '
                "return std::string(n, 'x').size(); }\n")
            (root / "cuda.cpp").write_text(r'''
extern "C" int ggml_probe(int);
extern "C" void __cxa_pure_virtual() __attribute__((weak));
extern "C" int ggml_backend_init(int n) {
    return ggml_probe(n) + (__cxa_pure_virtual != nullptr);
}
''')
            build = root / "build"
            self.run_command([
                "cmake", "-S", str(root), "-B", str(build),
                "-DCMAKE_C_COMPILER=" + CC, "-DCMAKE_CXX_COMPILER=" + CXX,
                "-DRUNTIME_HOOK=" + str(PORT / "linux-cuda-runtime.cmake"),
            ])
            self.run_command(["cmake", "--build", str(build), "-j", "2"])
            module = build / "libqvac-diffusion-ggml-cuda.so"
            self.check_module(module)
            exports = self.run_command([
                "nm", "-D", "--defined-only", str(module),
            ]).stdout
            self.assertIn("ggml_backend_init", exports)
            self.assertNotIn("ggml_probe", exports)
            self.assertNotIn("__cxa_pure_virtual", exports)
            # A C host starts without libstdc++; Python/ctypes could mask a
            # missing runtime by having already loaded one of its own.
            (root / "load.c").write_text(r'''
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
static int has_stdcxx(void) {
    FILE *maps = fopen("/proc/self/maps", "r");
    if (!maps) return 1;
    char line[4096];
    int found = 0;
    while (fgets(line, sizeof(line), maps)) {
        if (strstr(line, "libstdc++") || strstr(line, "libc++")) found = 1;
    }
    fclose(maps);
    return found;
}
int main(int argc, char **argv) {
    if (argc != 2 || has_stdcxx()) return 1;
    void *module = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!module) { fprintf(stderr, "%s\n", dlerror()); return 2; }
    int (*init)(int) = (int (*)(int))dlsym(module, "ggml_backend_init");
    if (!init || init(128) != 129 || has_stdcxx()) return 3;
    return dlclose(module);
}
''')
            loader = root / "load"
            self.run_command([CC, str(root / "load.c"), "-ldl", "-o", str(loader)])
            self.run_command([str(loader), str(module)])

    def test_checker_rejects_weak_runtime_import(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "weak.c"
            source.write_text(r'''
extern void __cxa_pure_virtual(void) __attribute__((weak));
void *probe(void) { return (void *)__cxa_pure_virtual; }
''')
            module = root / "libweak.so"
            self.run_command([CC, "-shared", "-fPIC", "-Wl,-z,defs",
                              str(source), "-o", str(module)])
            result = self.check_module(module, success=False)
            self.assertIn("__cxa_pure_virtual", result.stderr)


if __name__ == "__main__":
    unittest.main()
