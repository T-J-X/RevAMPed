#!/usr/bin/env python3
"""Read-only macOS Core Audio registration research, not a playback test.

Run: python3 research/codecs/probe_native_formats.py
No media is opened, no codec is installed, and no audio setting is changed.
Reproduces the documented AudioToolbox queries used by the codec audit.
"""

import ctypes
import datetime
import json
import platform
import subprocess


def main():
    if platform.system() != "Darwin":
        raise SystemExit("This research utility requires a macOS host.")

    audio = ctypes.CDLL("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox")
    unsigned = ctypes.c_uint32
    for name in ("AudioFormatGetPropertyInfo", "AudioFileGetGlobalInfoSize"):
        function = getattr(audio, name)
        function.argtypes = [unsigned, unsigned, ctypes.c_void_p, ctypes.POINTER(unsigned)]
        function.restype = ctypes.c_int32
    for name in ("AudioFormatGetProperty", "AudioFileGetGlobalInfo"):
        function = getattr(audio, name)
        function.argtypes = [
            unsigned, unsigned, ctypes.c_void_p,
            ctypes.POINTER(unsigned), ctypes.c_void_p,
        ]
        function.restype = ctypes.c_int32

    def query(property_code, size_function, value_function, specifier=None):
        property_id = int.from_bytes(property_code.encode("ascii"), "big")
        size = unsigned()
        specifier_pointer = ctypes.byref(specifier) if specifier is not None else None
        specifier_size = ctypes.sizeof(unsigned) if specifier is not None else 0
        status = getattr(audio, size_function)(
            property_id, specifier_size, specifier_pointer, ctypes.byref(size)
        )
        if status:
            return {"status": status, "stage": "size"}
        if size.value % ctypes.sizeof(unsigned) or size.value > 1024 * 1024:
            return {"status": "invalid_property_size", "bytes": size.value}
        values = (unsigned * (size.value // ctypes.sizeof(unsigned)))()
        status = getattr(audio, value_function)(
            property_id, specifier_size, specifier_pointer, ctypes.byref(size), values
        )
        if status:
            return {"status": status, "stage": "value"}
        return {
            "status": 0,
            "values": [value.to_bytes(4, "big").decode("latin1") for value in values],
        }

    def os_value(argument):
        return subprocess.check_output(["sw_vers", argument], text=True).strip()

    result = {
        "date": datetime.date.today().isoformat(),
        "platform": "macOS host process only",
        "os_version": os_value("-productVersion"),
        "os_build": os_value("-buildVersion"),
        "architecture": platform.machine(),
        "decoded_media": False,
        "decoder_format_ids": query(
            "acif", "AudioFormatGetPropertyInfo", "AudioFormatGetProperty"
        ),
        "readable_file_types": query(
            "afrf", "AudioFileGetGlobalInfoSize", "AudioFileGetGlobalInfo"
        ),
    }
    result["file_type_formats"] = {
        file_type: query(
            "fmid", "AudioFileGetGlobalInfoSize", "AudioFileGetGlobalInfo",
            unsigned(int.from_bytes(file_type.encode("latin1"), "big")),
        )
        for file_type in result["readable_file_types"].get("values", [])
    }
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
