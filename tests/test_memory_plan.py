import importlib.util
import json
import struct
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("memory_plan", ROOT / "scripts" / "memory_plan.py")
memory_plan = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(memory_plan)

DEVICE = {"id": "Vulkan0", "name": "Fake GPU", "total_mib": 8192, "free_mib": 8192}


def _string(value):
    data = value.encode()
    return struct.pack("<Q", len(data)) + data


def _value(value):
    if isinstance(value, str):
        return struct.pack("<I", 8) + _string(value)
    if isinstance(value, bool):
        return struct.pack("<I", 7) + struct.pack("<?", value)
    if isinstance(value, int):
        return struct.pack("<I", 4) + struct.pack("<I", value)
    if isinstance(value, float):
        return struct.pack("<I", 6) + struct.pack("<f", value)
    raise TypeError(type(value))


def write_gguf(path, kv, tensors):
    body = b""
    for key, value in kv.items():
        body += _string(key) + _value(value)
    info = b""
    for name, dims, ttype in tensors:
        info += _string(name) + struct.pack("<I", len(dims))
        for dim in dims:
            info += struct.pack("<Q", dim)
        info += struct.pack("<I", ttype) + struct.pack("<Q", 0)
    header = b"GGUF" + struct.pack("<I", 3) + struct.pack("<Q", len(tensors)) + struct.pack("<Q", len(kv))
    Path(path).write_bytes(header + body + info)


def model_kv(nextn=1):
    return {
        "general.architecture": "qwen35",
        "qwen35.block_count": 4,
        "qwen35.nextn_predict_layers": nextn,
        "qwen35.attention.head_count": 2,
        "qwen35.attention.head_count_kv": 1,
        "qwen35.attention.key_length": 64,
        "qwen35.attention.value_length": 64,
        "qwen35.embedding_length": 128,
        "qwen35.ssm.state_size": 16,
        "qwen35.ssm.inner_size": 32,
    }


def model_tensors():
    return [
        ("blk.0.ssm_in.weight", (4, 4), 0),
        ("blk.1.attn_q.weight", (256, 256), 0),
        ("blk.2.attn_q.weight", (256, 512), 0),
        ("blk.3.attn_q.weight", (256, 768), 0),
        ("token_embd.weight", (256, 1024), 0),
        ("output.weight", (256, 512), 0),
    ]


class MemoryPlan(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.model = self.work / "model.gguf"
        write_gguf(self.model, model_kv(), model_tensors())

    def plan(self, mode="shared", **kw):
        args = {"mode": mode, "ctx": 4096, "compute_override": 1.0, **kw}
        with mock.patch.object(memory_plan, "find_devices", return_value=[DEVICE]):
            return memory_plan.build_plan(str(self.model), **args)

    def test_reads_metadata_and_tensor_sizes(self):
        model = memory_plan.read_model(self.model)
        self.assertEqual(model["n_layer"], 4)
        self.assertEqual(model["nextn_layers"], 1)
        self.assertEqual(model["n_trunk"], 3)
        self.assertEqual(model["recurrent_layers"], {0})
        self.assertEqual(model["full_layers"], {1, 2, 3})
        self.assertEqual(model["token_bytes"], 1024 * 1024)
        self.assertEqual(model["output_bytes"], 512 * 1024)
        self.assertEqual(model["total_bytes"], (16 + 256 * 256 + 256 * 512 + 256 * 768 + 256 * 1024 + 256 * 512) * 4)

    def test_tied_output_falls_back_to_token_embedding(self):
        path = self.work / "tied.gguf"
        kv = {**model_kv(), "prism.hadamard.tied_output": True}
        tensors = [t for t in model_tensors() if t[0] != "output.weight"]
        write_gguf(path, kv, tensors)
        model = memory_plan.read_model(path)
        self.assertEqual(model["output_bytes"], model["token_bytes"])

    def test_ram_mode_never_needs_a_gpu(self):
        with mock.patch.object(memory_plan, "find_devices") as devices:
            p = memory_plan.build_plan(str(self.model), "ram", 4096, multi=4)
        devices.assert_not_called()
        self.assertTrue(p["ok"])
        self.assertEqual(p["ngl"], 0)
        self.assertEqual(p["device"], "none")
        self.assertEqual(p["total_gpu_mib"], 0.0)
        self.assertEqual(p["full_ngl"], 5)

    def test_ram_mode_keeps_model_metadata(self):
        p = memory_plan.build_plan(str(self.model), "ram", 4096)
        self.assertEqual(p["model_name"], "model.gguf")
        self.assertGreater(p["weights_total_mib"], 0.0)
        self.assertIn("memory: ram", memory_plan.format_text(p))

    def test_shared_offloads_largest_tail_that_fits(self):
        p = self.plan(vram_mb=4.27)
        self.assertTrue(p["ok"])
        self.assertEqual(p["ngl"], 4)
        self.assertEqual(p["layers_offloaded"], 4)
        self.assertEqual(p["layers_offloaded"], p["full_ngl"] - 1)
        self.assertFalse(p["full_fits"])
        self.assertGreaterEqual(p["headroom_mib"], 0.0)
        self.assertLess(p["headroom_mib"], 1)

    def test_shared_falls_back_to_cpu_when_no_layer_fits(self):
        p = self.plan(vram_mb=1.0)
        self.assertTrue(p["ok"])
        self.assertEqual(p["ngl"], 0)
        self.assertEqual(p["total_gpu_mib"], 0.0)
        self.assertTrue(any("running on CPU/RAM only" in w for w in p["warnings"]))

    def test_shared_full_offload_when_budget_allows(self):
        p = self.plan(vram_mb=5.0)
        self.assertTrue(p["ok"])
        self.assertEqual(p["ngl"], p["full_ngl"])
        self.assertTrue(p["full_fits"])

    def test_vram_requires_every_layer_and_fails_clearly(self):
        p = self.plan(mode="vram", vram_mb=4.27)
        self.assertFalse(p["ok"])
        self.assertEqual(p["ngl"], p["full_ngl"])
        self.assertFalse(p["full_fits"])
        self.assertGreater(p["full_gpu_mib"], 4.27)
        self.assertIn("vram mode needs", p["error"])
        self.assertIn("use --memory shared", p["error"])

        full = self.plan(mode="vram", vram_mb=5.0)
        self.assertTrue(full["ok"])
        self.assertEqual(full["ngl"], full["full_ngl"])
        self.assertEqual(full["total_gpu_mib"], full["full_gpu_mib"])

    def test_vram_rejects_partial_explicit_ngl(self):
        p = self.plan(mode="vram", vram_mb=5.0, ngl=4)
        self.assertFalse(p["ok"])
        self.assertIn("requires all 5 layers", p["error"])

    def test_explicit_ngl_zero_runs_on_cpu(self):
        p = self.plan(mode="shared", ngl=0)
        self.assertTrue(p["ok"])
        self.assertEqual(p["ngl"], 0)
        self.assertTrue(any("ngl=0" in w for w in p["warnings"]))

    def test_explicit_ngl_is_checked_against_budget_and_range(self):
        too_big = self.plan(mode="shared", vram_mb=1.0, ngl=2)
        self.assertFalse(too_big["ok"])
        self.assertIn("needs", too_big["error"])
        for ngl in (-1, 6):
            p = self.plan(mode="shared", vram_mb=10.0, ngl=ngl)
            self.assertFalse(p["ok"])
            self.assertIn("must be between 0 and 5", p["error"])

    def test_gpu_modes_reject_multiple_streams(self):
        for mode in ("shared", "vram"):
            p = self.plan(mode=mode, multi=2)
            self.assertFalse(p["ok"])
            self.assertIn("--multi", p["error"])

    def test_gpu_modes_require_positive_context(self):
        for mode in ("shared", "vram"):
            p = self.plan(mode=mode, ctx=0)
            self.assertFalse(p["ok"])
            self.assertIn("--ctx must be positive", p["error"])

    def test_kv_quantization_reduces_kv_budget(self):
        f16 = self.plan(vram_mb=6.0, kv="f16")
        kv8 = self.plan(vram_mb=6.0, kv="kv8")
        kv6 = self.plan(vram_mb=6.0, kv="kv6")
        kv5 = self.plan(vram_mb=6.0, kv="kv5")
        self.assertEqual([p["kv_type"] for p in (f16, kv8, kv6, kv5)], ["f16", "kv8", "kv6", "kv5"])
        self.assertGreater(f16["kv_gpu_mib"], kv8["kv_gpu_mib"])
        self.assertGreater(kv8["kv_gpu_mib"], kv6["kv_gpu_mib"])
        self.assertGreater(kv6["kv_gpu_mib"], kv5["kv_gpu_mib"])
        self.assertEqual(memory_plan.kv_type_factor("unknown"), (1.0, "f16"))

    def test_spec_depth_loads_mtp_block_and_scales_recurrent_state(self):
        plain = self.plan(mode="vram", vram_mb=100.0)
        spec = self.plan(mode="vram", vram_mb=100.0, spec_depth=1)
        self.assertTrue(plain["ok"] and spec["ok"])
        self.assertGreater(spec["total_gpu_mib"], plain["total_gpu_mib"])
        self.assertEqual(spec["spec_depth"], 1)

    def test_spec_depth_is_disabled_for_models_without_mtp(self):
        path = self.work / "no-mtp.gguf"
        write_gguf(path, model_kv(nextn=0), [t for t in model_tensors() if not t[0].startswith("blk.3.")])
        with mock.patch.object(memory_plan, "find_devices", return_value=[DEVICE]):
            p = memory_plan.build_plan(str(path), "shared", 4096, spec_depth=2, vram_mb=100.0, compute_override=1.0)
        self.assertTrue(p["ok"])
        self.assertEqual(p["spec_depth"], 0)
        self.assertTrue(any("no MTP layer" in w for w in p["warnings"]))

    def test_device_selection_and_errors(self):
        two = [DEVICE, {"id": "Vulkan1", "name": "Other GPU", "total_mib": 4096, "free_mib": 4096}]
        with mock.patch.object(memory_plan, "find_devices", return_value=two):
            p = memory_plan.build_plan(str(self.model), "shared", 4096, vram_mb=5.0, device="Vulkan1", compute_override=1.0)
            bad = memory_plan.build_plan(str(self.model), "shared", 4096, vram_mb=5.0, device="Vulkan9", compute_override=1.0)
        self.assertTrue(p["ok"])
        self.assertEqual(p["device"], "Vulkan1")
        self.assertFalse(bad["ok"])
        self.assertIn("not found", bad["error"])

    def test_find_devices_parses_and_sorts_free_memory(self):
        output = ("Vulkan0: Fake GPU (8192 MiB, 4096 MiB free)\n"
                  "Vulkan1: Faster GPU (8192 MiB, 7000 MiB free)\n")
        with mock.patch.object(memory_plan.subprocess, "run",
                               return_value=SimpleNamespace(stdout=output, stderr="")):
            devices = memory_plan.find_devices(str(self.model))
        self.assertEqual([d["id"] for d in devices], ["Vulkan1", "Vulkan0"])
        self.assertEqual(devices[0]["free_mib"], 7000)

    def test_find_devices_reports_missing_server_and_devices(self):
        with self.assertRaisesRegex(RuntimeError, "llama-server not found"):
            memory_plan.find_devices(str(self.work / "missing"))
        with mock.patch.object(memory_plan.subprocess, "run", return_value=SimpleNamespace(stdout="", stderr="")):
            with self.assertRaisesRegex(RuntimeError, "no GPU device"):
                memory_plan.find_devices(str(self.model))

    def test_cli_json_and_env_output(self):
        import contextlib
        import io

        def run_cli(*extra):
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(memory_plan.sys, "argv", ["memory_plan.py", "--model", str(self.model), *extra]):
                with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                    rc = memory_plan.main()
            return rc, out.getvalue(), err.getvalue()

        rc, out, _ = run_cli("--mode", "ram", "--format", "json")
        self.assertEqual(rc, 0)
        self.assertTrue(json.loads(out)["ok"])
        rc, out, err = run_cli("--mode", "shared", "--format", "env", "--server", str(self.work / "missing"))
        self.assertEqual(rc, 2)
        self.assertEqual(out, "")
        self.assertIn("llama-server not found", err)


if __name__ == "__main__":
    unittest.main()

