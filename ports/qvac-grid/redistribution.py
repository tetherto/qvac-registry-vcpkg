"""Inventory the reviewed npm payload, not the entire build environment.

Run only during the trusted native build. Staging verifies this inventory's
hashes and rejects unlisted payloads; it must never regenerate it from prebuilds.
"""

import argparse
import hashlib
import importlib.metadata
import json
import re
import subprocess
import sys
from pathlib import Path


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def inventory(source, dist, supplement):
    sys.path.insert(0, str(source / "tools/aot"))
    import license_inventory as licenses

    templates = {}
    for file in (source / "kernels/packages").glob("*/*/manifest.json"):
        templates[str(file.parent.relative_to(source / "kernels/packages"))] = json.loads(file.read_text())
    approved = {}
    for file in (dist / "lib/qvac-grid").glob("*/*/manifest.json"):
        package = str(file.parent.relative_to(dist / "lib/qvac-grid"))
        if package not in templates:
            raise ValueError("Unreviewed Grid kernel package: " + package)
        template = templates[package]
        declared = {record["file"] for record in template["kernels"]}
        actual = json.loads(file.read_text())
        for record in actual["kernels"]:
            if record["file"] not in declared or not record.get("provenance", {}).get("producer"):
                raise ValueError("Unreviewed kernel origin: " + record["file"])
            _, keys = licenses.classify(record["file"])
            texts = [text.strip() for key in keys for text in licenses.LICENSES[key][1].split(",")]
            for text in texts:
                if not (dist / "share/qvac-grid/kernels/licenses" / text).is_file():
                    raise ValueError("Missing kernel license: " + text)
            binary = file.parent / record["file"]
            if record.get("shared"):
                # Stored once per target (Grid tools/aot/package_layout.py).
                if not re.fullmatch(r"[0-9a-f]{64}", record["sha256"]):
                    raise ValueError("Invalid shared kernel record: " + record["file"])
                binary = file.parent.parent / "_shared" / record["sha256"] / record["file"]
            if binary.stat().st_size != record["bytes"] or digest(binary) != record["sha256"]:
                raise ValueError("Kernel integrity mismatch: " + str(binary))
            approved[str(binary.relative_to(dist))] = {"licenses": [licenses.LICENSES[key][0] for key in keys]}
        for record in actual.get("data_files", []):
            if record["file"] not in {r["file"] for r in template.get("data_files", [])}:
                raise ValueError("Unreviewed package data: " + record["file"])
            data = file.parent / record["file"]
            json.loads(data.read_text())
            if data.stat().st_size != record["bytes"] or digest(data) != record["sha256"]:
                raise ValueError("Package data integrity mismatch: " + str(data))
            approved[str(data.relative_to(dist))] = {"licenses": ["Apache-2.0"]}
        approved[str(file.relative_to(dist))] = {"licenses": ["Apache-2.0"]}

    # Grid also installs its QSA indexer and hyperconnection tvm-ffi modules
    # beside the packages (lib/qvac-grid/<target>/*.so). Where a reviewed
    # package ships the same module (SM90 qwen4_exp), the top-level copy must be
    # byte-identical to it. Where none does (SM121), accept only a module the
    # upstream spec declares for that target, licensed like a package kernel.
    verified = {}
    for relative, record in approved.items():
        parts = relative.split("/")
        # lib/qvac-grid/<target>/<package>/<file> or lib/qvac-grid/<target>/_shared/<sha256>/<file>
        if (len(parts) == 5 or (len(parts) == 6 and parts[3] == "_shared")) and parts[-1].endswith(".so"):
            verified.setdefault((parts[2], parts[-1]), []).append((digest(dist / relative), record))
    spec = json.loads((source / "kernels/specs/tvm_ffi_modules.json").read_text())
    for file in sorted((dist / "lib/qvac-grid").glob("*/*.so")):
        relative = str(file.relative_to(dist))
        target = file.parent.name
        packaged = verified.get((target, file.name))
        if packaged:
            actual = digest(file)
            for package_digest, record in packaged:
                if package_digest == actual:
                    approved[relative] = {**record, "duplicateOf": "reviewed package kernel"}
                    break
            continue
        if not any(
            target in module["targets"] and re.fullmatch(re.escape(module["output"]) + "_" + target + "[a-z]?\\.so", file.name)
            for module in spec["modules"]
        ):
            continue
        _, keys = licenses.classify(file.name)
        for key in keys:
            for text in licenses.LICENSES[key][1].split(","):
                if not (dist / "share/qvac-grid/kernels/licenses" / text.strip()).is_file():
                    raise ValueError("Missing kernel license: " + text.strip())
        approved[relative] = {"licenses": [licenses.LICENSES[key][0] for key in keys], "module": "kernels/specs/tvm_ffi_modules.json"}

    records = {}
    for file in sorted(dist.rglob("*")):
        if not file.is_file():
            continue
        relative = str(file.relative_to(dist))
        # These are the only trees the @qvac/grid platform package stages.
        if not (relative.startswith(("bin/", "lib/qvac-grid/", "share/qvac-grid/")) or re.fullmatch(r"lib/[^/]+\.so(?:\..*)?", relative)):
            continue
        if relative in {"share/qvac-grid/redistribution.json", "share/qvac-grid/vcpkg.spdx.json", "share/qvac-grid/vcpkg_abi_info.txt"}:
            continue
        record = approved.get(relative)
        if relative in {"bin/qvac_grid_server", "bin/qvac_grid_rank_worker"}:
            dynamic = subprocess.check_output(["readelf", "-d", str(file)], text=True)
            needed = re.findall(r"\(NEEDED\).*?\[(.*?)\]", dynamic)
            # A static LGPL library needs a different distribution/source policy.
            for name in ("libunistring.so.", "libzmq.so."):
                if not any(item.startswith(name) for item in needed):
                    raise ValueError("Expected dynamic linkage to " + name + " in " + relative)
            record = {"licenses": ["Apache-2.0 and embedded sources; see NOTICE"], "needed": needed}
        elif relative == "lib/libxgrammar_bindings.so":
            wheel = importlib.metadata.distribution("xgrammar")
            if wheel.version != "0.2.7" or digest(file) != digest(wheel.locate_file("xgrammar/libxgrammar_bindings.so")):
                raise ValueError("Only the reviewed XGrammar 0.2.7 wheel library may be bundled")
            record = {"licenses": ["Apache-2.0", "BSD-2-Clause (picojson)"], "distribution": "xgrammar==0.2.7"}
        elif relative.startswith("share/qvac-grid/"):
            name = relative.removeprefix("share/qvac-grid/")
            original = source / name
            if name.startswith("distribution/"):
                original = supplement / name.removeprefix("distribution/")
            if original.is_file() and digest(file) == digest(original):
                record = {"licenses": ["See accompanying LICENSE and NOTICE files"]}
            elif name in {"runtime-requirements.json", "runtime-check.mjs", "copyright", "usage"}:
                record = {"licenses": ["Apache-2.0"]}
        elif relative.startswith("lib/qvac-grid/model_defaults/"):
            original = source / "configs" / relative.removeprefix("lib/qvac-grid/")
            if original.is_file() and digest(file) == digest(original):
                record = {"licenses": ["Apache-2.0"]}
        elif relative == "lib/qvac-grid/registry/models.json":
            json.loads(file.read_text())
            record = {"licenses": ["Apache-2.0 (SGLang registry metadata)"]}
        if record is None:
            raise ValueError("Unreviewed npm payload (do not bundle vendor runtimes/caches): " + relative)
        records[relative] = {**record, "sha256": digest(file), "bytes": file.stat().st_size}
    for original in (source / "kernels/licenses").glob("*.txt"):
        if "share/qvac-grid/kernels/licenses/" + original.name not in records:
            raise ValueError("Missing upstream license/notice: " + original.name)
    for name in ("NOTICE.txt", "cppzmq.txt", "GPL-3.0.txt", "LGPL-3.0.txt"):
        if "share/qvac-grid/distribution/" + name not in records:
            raise ValueError("Missing distribution license: " + name)
    return {"schemaVersion": 1, "files": records}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--dist", type=Path, required=True)
    parser.add_argument("--supplement", type=Path, required=True)
    args = parser.parse_args()
    output = args.dist / "share/qvac-grid/redistribution.json"
    output.write_text(json.dumps(inventory(args.source, args.dist, args.supplement), indent=2) + "\n")
