# convP

**Ultra High-Performance PDF-to-PNG Converter in Pure Zig**

`convP` is a zero-dependency, pure Zig (0.15.2) PDF renderer and lossless PNG encoder built from scratch — no `libc`, no `poppler`, no `mupdf`, no `ghostscript`, no `libpng`, and no `zlib`. It combines a bounded-memory streaming band architecture with multi-threaded sub-pixel rasterization to convert single- and multi-page PDF documents cleanly from standard resolutions all the way up to **100,000 DPI**.

## Catatan Author

> [!NOTE]
> Proyek ini buatan AI menggunakan **Antigravity**, ini cuma *fun project* aja. Kalau mau ambil atau pakai silahkan aja, jangan lupa cantumkan sumber sesuai dengan [MIT License](LICENSE).

---

## Features

- **100% Pure Zig & Zero Dependencies** — Self-contained executable with no external C/system libraries or `libc` linkage.
- **Bounded-Memory Band Streaming (up to 100,000 DPI)** — Streams scanline batches within a fixed **64 MB** pixel buffer budget so ultra-high-DPI renders never blow up RAM.
- **Persistent Multi-Threaded CPU Rasterizer** — Reusable worker thread pool, lock-free atomic tile work stealing (`WorkDispatcher`), 64-byte cache-line aligned worker contexts, and retained per-worker scratchpad arenas.
- **High-Precision Vector & Transparency Engine**:
  - 8x sub-pixel vertical anti-aliasing with continuous horizontal coverage
  - Iterative multi-clipping path intersection (`W` / `W*`) across fills, images, and shadings
  - Line stroke geometry with butt/round/square caps, miter/round/bevel joins, and dash patterns (`d`)
  - Axial shadings (`ShadingType 2`) with PDF function evaluation (Type 0 Sampled, Type 2 Exponential, Type 3 Stitching)
  - Soft masks (`/SMask`) with ISO 32000-1 §11.6.5.3 subtractive CMYK luminosity calculation and transparency group opacity propagation
  - Bilinear texture sampling with alpha/stencil mask compositing
- **Broad PDF Support**:
  - Lazy page content decoding and cached `/ObjStm` / indirect object resolution
  - Stream filters: `FlateDecode` (with PNG/TIFF predictors), `ASCIIHexDecode`, `ASCII85Decode`, `RunLengthDecode`, `DCTDecode` (JPEG), `JPXDecode` (JPEG 2000), and chained filter pipelines
  - Color spaces: `DeviceRGB`, `DeviceGray`, `DeviceCMYK`, `Indexed`, `Separation`, `DeviceN`, `CalRGB`, `CalGray`, and `ICCBased`
  - Embedded `TrueType` outline decoding, PDF `/Encoding` tables (`WinAnsiEncoding`, `MacRomanEncoding`, `StandardEncoding`, `/Differences`), and built-in Standard vector glyph fallback
  - Form XObjects, Image XObjects, inline images, and multi-page range selection
- **Pure-Zig Lossless Streaming PNG Encoder** — Parallel adaptive scanline filter selection with session-reusable worker pool, custom LZ77 + Huffman Deflate, CRC32, and Adler32 with 100% lossless output.

---

## Quick Installation

### One-Line Install (Linux / macOS)

```bash
curl -fsSL https://raw.githubusercontent.com/encu2/convP/main/install.sh | bash
```

> If Zig `0.15.2+` is not already installed on your machine, `install.sh` automatically downloads a temporary, SHA-256-verified Zig `0.15.2` toolchain for the build and cleans it up afterward.

### Install from Local Clone

```bash
git clone https://github.com/encu2/convP.git
cd convP
./install.sh
```

### Installer Options

```bash
# Install to a custom prefix (binary goes to /opt/convP/bin/convP)
./install.sh --prefix /opt/convP

# Run the unit test suite before installing
./install.sh --test

# Choose optimization mode (ReleaseFast | ReleaseSafe | ReleaseSmall)
./install.sh --optimize ReleaseFast

# Uninstall convP
./install.sh --uninstall
```

### Manual Build with Zig

Requires **Zig 0.15.2** or newer:

```bash
zig build -Doptimize=ReleaseFast
./zig-out/bin/convP --help
```

---

## Usage

```bash
convP <input.pdf> [options]
```

### CLI Options

| Option | Description | Default |
|---|---|---|
| `--dpi <num>` | Rendering resolution (`1` to `100000`) | `300` |
| `-o, --output <path>` | Output PNG path (multi-page adds `_page_<N>.png`) | `<input>.png` / `<input>_page_<N>.png` |
| `-p, --page <num>` | Convert a single specific page (1-based) | All pages |
| `--pages <num>` | Convert pages `1` through `<num>` | All pages |
| `--minp <num>` | First page in range (1-based) | `1` |
| `--maxp <num>` | Last page in range (1-based) | Last page |
| `-v, --verbose` | Print rendering stats, timing breakdown, and pipeline info | Off |
| `-V, --version` | Print version information | — |
| `-h, --help` | Show usage help | — |

### Examples

```bash
# Convert all pages of a PDF at 300 DPI
convP document.pdf

# Convert page 1 at 600 DPI with custom output path and verbose breakdown
convP document.pdf -p 1 --dpi 600 -o cover.png -v

# Convert pages 2 through 5 at 300 DPI
convP document.pdf --minp 2 --maxp 5

# Ultra-high-resolution render (bounded 64 MB RAM streaming)
convP blueprint.pdf -p 1 --dpi 3000 -v
```

---

## Project Structure

```text
convP/
├── build.zig                    # Zig build configuration
├── build.zig.zon                # Zig package manifest (zero dependencies)
├── install.sh                   # Cross-platform build & install script
├── LICENSE                      # MIT License
├── README.md
├── src/
│   ├── main.zig                 # CLI entry point & band streaming pipeline
│   ├── compress/
│   │   ├── adler32.zig          # Adler-32 checksum
│   │   ├── crc32.zig            # CRC-32 checksum
│   │   ├── deflate.zig          # Pure-Zig LZ77 / Huffman Deflate compressor
│   │   └── inflate.zig          # Pure-Zig RFC 1951 Inflate decompressor
│   ├── font/
│   │   ├── standard_glyphs.zig  # Built-in Standard-14 vector glyph paths
│   │   └── truetype.zig         # TrueType (TTF) outline & cmap parser
│   ├── image/
│   │   ├── jpeg.zig             # Pure-Zig JPEG (DCTDecode) decoder
│   │   └── jpx.zig              # Pure-Zig JPEG 2000 (JPXDecode) decoder
│   ├── pdf/
│   │   ├── types.zig            # PDF object model
│   │   ├── lexer.zig            # PDF tokenizer
│   │   ├── parser.zig           # XRef, object stream & filter pipeline parser
│   │   ├── predictor.zig        # PNG/TIFF stream unpredictors
│   │   └── interpreter.zig      # Graphics state, XObjects, shading & SMask engine
│   ├── png/
│   │   └── writer.zig           # Streaming lossless PNG encoder & roundtrip decoder
│   └── raster/
│       ├── geom.zig             # Matrix, Point, BoundingBox, Color & SoftMask
│       ├── curve.zig            # Adaptive Bézier curve flattening
│       ├── stroke.zig           # Path stroking (caps, joins, miters, dashes)
│       └── rasterizer.zig       # Parallel scanline rasterizer & multi-clip engine
└── tests/
    └── fixtures/                # Lightweight synthetic PDF test fixtures
```

---

## Testing

Run the full built-in unit and lossless roundtrip test suite:

```bash
zig build test
```

Or run directly via `zig test`:

```bash
zig test src/main.zig
```

---

## License

Released under the [MIT License](LICENSE).
