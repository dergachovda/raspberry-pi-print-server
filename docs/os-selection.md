# Pi Zero W OS Comparison

Research findings for OS selection on Raspberry Pi Zero W for print-server use case.

## Recommendation

**Use Raspberry Pi OS Lite (32-bit)** — best balance of functionality, support, and resource efficiency for Pi Zero W CUPS server.

> **Architecture Note:** The Raspberry Pi Zero W uses a **32-bit ARMv6** processor. 64-bit OS images are **not supported** on the Pi Zero W — you must use the 32-bit image.

### Key Specs

| Metric | Pi Zero W | CUPS Requirement | Status |
|--------|-----------|------------------|--------|
| RAM | 512 MB | 50-100MB | ✅ Sufficient |
| CPU | 1GHz single-core | Modest | ✅ Adequate |
| Storage | 4GB+ SD card | 25-50MB + spool | ✅ Adequate |
| Network | WiFi 802.11n | Basic connectivity | ✅ Sufficient |

### Why Raspberry Pi OS Lite?

- Official Raspberry Pi Foundation product
- Stable, well-documented, large community
- Lightweight (2GB image, low RAM usage)
- Easy SSH remote management
- Simple CUPS installation
- Long-term support
