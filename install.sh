#!/usr/bin/env bash
# ==============================================================================
#           SundaPy Compiler & Runtime Installer
# ==============================================================================
# Skrip instalasi dan kompilasi mandiri untuk SundaPy & SundaFetch.
# Mendukung profil optimasi Zig 0.17 (-Doptimize=small|fast|safe|debug) serta
# penentuan versi SemVer (-V/--version: X.Y.Z = release, X.Y.Z-tag = pre-release).
# ==============================================================================

set -e

# Pastikan selalu berjalan dari root repo tempat install.sh berada
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Warna Terminal
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

# Default Konfigurasi
OPTIMIZE_MODE=""
AUTO_YES=false
INSTALL_DIR="$HOME/.local/bin"
BUILD_VERSION=""
UPDATE_ZON_VERSION=false

show_help() {
    echo -e "${BOLD}Penggunaan:${NC}"
    echo -e "  ./install.sh [OPSI...]\n"
    echo -e "${BOLD}Opsi Profil Rilis (Zig 0.17):${NC}"
    echo -e "  -s, --small, --release-small   Kompilasi mode small (${GREEN}Default${NC}, auto-strip, sundapy ~2.5 MB)"
    echo -e "  -f, --fast,  --release-fast    Kompilasi mode fast (kecepatan eksekusi maksimal, auto-strip)"
    echo -e "  --safe, --release-safe         Kompilasi mode safe (runtime safety checks aktif)"
    echo -e "  -d, --debug                    Kompilasi mode debug (DWARF stack trace penuh)\n"
    echo -e "${BOLD}Opsi Versi & Instalasi:${NC}"
    echo -e "  -V, --version <SEMVER>         Tetapkan versi build & sinkronkan ke build.zig.zon"
    echo -e "                                 Format: 0.0.3 (release), 1.9.4-alpha, 2.2.7-beta"
    echo -e "  -y, --yes                      Instal otomatis ke direktori target tanpa prompt konfirmasi"
    echo -e "  -p, --prefix <DIR>             Tentukan direktori target instalasi (Default: ~/.local/bin)"
    echo -e "  -h, --help                     Tampilkan panduan bantuan ini\n"
    echo -e "${BOLD}Contoh Penggunaan:${NC}"
    echo -e "  ./install.sh                              # Mode interaktif (pilih profil via menu)"
    echo -e "  ./install.sh -s -y                        # Instal otomatis mode small (versi dari build.zig.zon)"
    echo -e "  ./install.sh -s -V 0.1.0 -y               # Build rilis stabil 0.1.0 & instal otomatis"
    echo -e "  ./install.sh -f -V 1.9.4-alpha -y         # Build pre-release 1.9.4-alpha mode fast"
    echo -e "  ./install.sh -d                           # Kompilasi mode debug untuk pengembangan"
    echo -e "  ./install.sh -p /usr/local/bin -y         # Instal ke direktori sistem (butuh izin write)"
    exit 0
}

# Parsing Argumen CLI
while [[ $# -gt 0 ]]; do
    case "$1" in
        -s|--small|--release-small)
            OPTIMIZE_MODE="small"
            shift
            ;;
        -f|--fast|--release-fast)
            OPTIMIZE_MODE="fast"
            shift
            ;;
        --safe|--release-safe)
            OPTIMIZE_MODE="safe"
            shift
            ;;
        -d|--debug)
            OPTIMIZE_MODE="debug"
            shift
            ;;
        -V|--version)
            if [[ -z "${2:-}" ]]; then
                echo -e "${RED}[x] Opsi $1 memerlukan argumen versi SemVer (mis. 0.1.0 atau 1.9.4-alpha).${NC}"
                exit 1
            fi
            BUILD_VERSION="$2"
            UPDATE_ZON_VERSION=true
            shift 2
            ;;
        --version=*)
            BUILD_VERSION="${1#*=}"
            UPDATE_ZON_VERSION=true
            shift
            ;;
        -y|--yes)
            AUTO_YES=true
            shift
            ;;
        -p|--prefix)
            if [[ -z "${2:-}" ]]; then
                echo -e "${RED}[x] Opsi $1 memerlukan path direktori target.${NC}"
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --prefix=*)
            INSTALL_DIR="${1#*=}"
            shift
            ;;
        -h|--help)
            show_help
            ;;
        *)
            echo -e "${RED}[x] Opsi tidak dikenal: $1${NC}"
            echo -e "Gunakan ${YELLOW}./install.sh --help${NC} untuk melihat daftar opsi yang tersedia."
            exit 1
            ;;
    esac
done

echo -e "${CYAN}======================================================${NC}"
echo -e "${CYAN}${BOLD}       SundaPy Compiler Builder & Installer${NC}"
echo -e "${CYAN}======================================================${NC}"

# 1. Cek dependencies
echo -e "\n${BOLD}[1/4] Memeriksa Prasyarat Sistem & Versi...${NC}"
if ! command -v zig &> /dev/null; then
    echo -e "${RED}[!] Zig compiler tidak ditemukan! Harap pasang Zig 0.17.x (0.17.1 direkomendasikan).${NC}"
    exit 1
fi
ZIG_VER=$(zig version)
echo -e "  ${GREEN}✔${NC} Zig Compiler: ${CYAN}v${ZIG_VER}${NC}"
case "$ZIG_VER" in
    0.17.*) ;;
    *) echo -e "${YELLOW}[!] Peringatan: SundaPy menargetkan Zig 0.17.x (terdeteksi v${ZIG_VER}); build kemungkinan gagal.${NC}" ;;
esac

if ! command -v python3 &> /dev/null; then
    echo -e "${RED}[!] Python3 tidak ditemukan! Harap pasang Python 3.${NC}"
    exit 1
fi
PY_VER=$(python3 --version | cut -d' ' -f2)
echo -e "  ${GREEN}✔${NC} Python: ${CYAN}v${PY_VER}${NC}"

# Baca atau validasi SemVer dari build.zig.zon
if [ -z "$BUILD_VERSION" ]; then
    BUILD_VERSION=$(python3 - << 'PYEOF'
import re
with open("build.zig.zon", "r", encoding="utf-8") as f:
    m = re.search(r'\.version\s*=\s*"([^"]+)"', f.read())
print(m.group(1) if m else "0.1.0")
PYEOF
)
fi

SEMVER_REGEX='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-((0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*)(\.(0|[1-9][0-9]*|[0-9]*[a-zA-Z-][0-9a-zA-Z-]*))*))?$'
if [[ ! "$BUILD_VERSION" =~ $SEMVER_REGEX ]]; then
    echo -e "${RED}[x] Format versi tidak valid: '${BUILD_VERSION}'${NC}"
    echo -e "    Gunakan SemVer standar: ${CYAN}0.0.3${NC} (release), ${CYAN}1.9.4-alpha${NC}, atau ${CYAN}2.2.7-beta${NC}."
    exit 1
fi

if [[ "$BUILD_VERSION" == *-* ]]; then
    VER_CHANNEL="${BUILD_VERSION#*-}"
else
    VER_CHANNEL="release"
fi

if [ "$UPDATE_ZON_VERSION" = true ]; then
    python3 - "$BUILD_VERSION" << 'PYEOF'
import re, sys
ver = sys.argv[1]
with open("build.zig.zon", "r", encoding="utf-8") as f:
    txt = f.read()
new_txt, n = re.subn(r'(\.version\s*=\s*")[^"]+(")', rf'\g<1>{ver}\g<2>', txt, count=1)
if n != 1:
    sys.exit("Gagal memperbarui .version di build.zig.zon")
with open("build.zig.zon", "w", encoding="utf-8") as f:
    f.write(new_txt)
PYEOF
    echo -e "  ${GREEN}✔${NC} Versi disinkronkan ke build.zig.zon: ${CYAN}${BUILD_VERSION}${NC} (${BOLD}${VER_CHANNEL}${NC})"
else
    echo -e "  ${GREEN}✔${NC} Versi build: ${CYAN}${BUILD_VERSION}${NC} (${BOLD}${VER_CHANNEL}${NC})"
fi

# 2. Pemilihan Mode Optimasi (Jika belum ditentukan lewat argumen)
if [ -z "$OPTIMIZE_MODE" ]; then
    echo -e "\n${BOLD}Pilih Profil Optimasi Kompilasi:${NC}"
    echo -e "  ${GREEN}1) -Doptimize=small${NC} [Default] -> Ukuran binary kecil (${BOLD}~2.5 MB${NC}), auto-strip"
    echo -e "  ${CYAN}2) -Doptimize=fast${NC}           -> Kecepatan eksekusi CPU/GPU maksimal, auto-strip"
    echo -e "  ${CYAN}3) -Doptimize=safe${NC}           -> Runtime safety checks penuh"
    echo -e "  ${YELLOW}4) -Doptimize=debug${NC}          -> Stack trace lengkap untuk developer"
    read -rp "Masukkan pilihan [1/2/3/4] (Default: 1): " user_choice
    case "$user_choice" in
        2) OPTIMIZE_MODE="fast" ;;
        3) OPTIMIZE_MODE="safe" ;;
        4) OPTIMIZE_MODE="debug" ;;
        *) OPTIMIZE_MODE="small" ;;
    esac
fi

echo -e "  ${GREEN}✔${NC} Profil terpilih: ${BOLD}${OPTIMIZE_MODE}${NC}"

# 3. Sinkronisasi Embedded Datatype, Stdlib & Template Dokumentasi
echo -e "\n${BOLD}[2/4] Menyinkronkan Embedded Datatype (SundaPy), Stdlib (SundaFetch) & Templates...${NC}"
python3 - << 'PYEOF'
import os, shutil

datatype_files = []
stdlib_files = []
for root, _, files in os.walk("src/datatype"):
    for file in files:
        if file.endswith(".zig"):
            path = os.path.join(root, file).replace("\\", "/")
            rel_path = os.path.relpath(path, "src/datatype").replace("\\", "/")
            embed_path = "datatype/" + rel_path
            if rel_path.startswith("sundapy_std/"):
                std_rel = rel_path[len("sundapy_std/"):]
                stdlib_files.append((std_rel, embed_path))
            else:
                datatype_files.append((rel_path, embed_path))

datatype_files.sort(key=lambda x: x[0])
stdlib_files.sort(key=lambda x: x[0])

with open("src/embedded_datatype.zig", "w", encoding="utf-8") as out:
    out.write("pub const files = [_]struct { []const u8, []const u8 }{\n")
    for rel_path, embed_path in datatype_files:
        out.write(f'    .{{ "{rel_path}", @embedFile("{embed_path}") }},\n')
    out.write("};\n")

with open("src/embedded_stdlib.zig", "w", encoding="utf-8") as out:
    out.write("pub const files = [_]struct { []const u8, []const u8 }{\n")
    for std_rel, embed_path in stdlib_files:
        out.write(f'    .{{ "{std_rel}", @embedFile("{embed_path}") }},\n')
    out.write("};\n")

for doc in ("AGENTS.md", "SUNDAPY_GUIDE.md"):
    dst = os.path.join("src/cli/templates", doc)
    if os.path.exists(doc) and os.path.isdir("src/cli/templates"):
        shutil.copyfile(doc, dst)

print(f"SYNCED_DATATYPE={len(datatype_files)} SYNCED_STDLIB={len(stdlib_files)}")
PYEOF
echo -e "  ${GREEN}✔${NC} Embedded datatypes, stdlibs, dan template docs siap disematkan."

# 4. Compile menggunakan Zig
echo -e "\n${BOLD}[3/4] Mengompilasi SundaPy & SundaFetch v${BUILD_VERSION} (Mode: ${OPTIMIZE_MODE})...${NC}"
rm -rf .zig-cache zig-out
zig build -Doptimize="${OPTIMIZE_MODE}" -Dversion="${BUILD_VERSION}"

echo -e "\n${GREEN}✔ Kompilasi Berhasil!${NC} Versi & ukuran binary:"
echo -e "  - $(./zig-out/bin/sundapy --version)"
echo -e "  - $(./zig-out/bin/sundafetch --version)"
ls -lh zig-out/bin/ | awk 'NR>1 {printf "  - %-12s : %s\n", $9, $5}'

# 5. Instalasi ke Target Directory
install_binaries() {
    echo -e "\n${BOLD}Memasang binary ke ${INSTALL_DIR}...${NC}"
    mkdir -p "${INSTALL_DIR}"
    install -m 0755 zig-out/bin/sundapy "${INSTALL_DIR}/sundapy"
    install -m 0755 zig-out/bin/sundafetch "${INSTALL_DIR}/sundafetch"
    echo -e "${GREEN}✔ Berhasil memasang:${NC}"
    echo -e "  - ${INSTALL_DIR}/sundapy ($( "${INSTALL_DIR}/sundapy" --version ))"
    echo -e "  - ${INSTALL_DIR}/sundafetch ($( "${INSTALL_DIR}/sundafetch" --version ))"

    # Verifikasi PATH
    if [[ ":$PATH:" != *":${INSTALL_DIR}:"* ]]; then
        echo -e "\n${YELLOW}⚠ Peringatan: ${INSTALL_DIR} belum terdaftar di variabel PATH Anda.${NC}"
        echo -e "Tambahkan baris berikut ke file konfigurasi shell Anda (~/.bashrc atau ~/.zshrc):"
        echo -e "  ${BOLD}export PATH=\"${INSTALL_DIR}:\$PATH\"${NC}"
        echo -e "Kemudian jalankan: ${CYAN}source ~/.bashrc${NC}"
    else
        echo -e "  ${GREEN}✔${NC} PATH terverifikasi: perintah ${BOLD}sundapy${NC} & ${BOLD}sundafetch${NC} siap digunakan secara global!"
    fi
}

echo -e "\n${BOLD}[4/4] Tahap Instalasi Global...${NC}"
if [ "$AUTO_YES" = true ]; then
    install_binaries
else
    echo -e "Apakah Anda ingin memasang binary ini ke ${CYAN}${INSTALL_DIR}${NC}? (y/n)"
    read -rp "[y/N]: " confirm_install
    if [[ "$confirm_install" =~ ^([yY][eE][sS]|[yY])$ ]]; then
        install_binaries
    else
        echo -e "${YELLOW}[i] Instalasi global dilewati. Binary tetap tersedia di ./zig-out/bin/{sundapy,sundafetch}${NC}"
    fi
fi

echo -e "\n${CYAN}======================================================${NC}"
echo -e "${GREEN}${BOLD}              PROSES INSTALASI SELESAI                ${NC}"
echo -e "${CYAN}======================================================${NC}"
echo -e "Panduan Cepat:"
echo -e "  1. Cek versi terpasang  : ${CYAN}sundapy --version${NC}  /  ${CYAN}sundafetch -v${NC}"
echo -e "  2. Inisialisasi proyek  : ${CYAN}sundapy init${NC}"
echo -e "  3. Jalankan skrip Python: ${CYAN}sundapy skrip.py${NC}"
echo -e "  4. Transpile Zig 1:1    : ${CYAN}sundapy --transpile skrip.py${NC}"
echo -e "  5. Build tiny static ELF: ${CYAN}sundapy build --no-libc --no-panic skrip.py${NC}"
echo -e "  6. Unduh modul PyPI     : ${CYAN}sundafetch <package>${NC}  /  ${CYAN}sundapy fetch <package>${NC}"
echo -e "  7. Cek opsi lainnya     : ${CYAN}sundapy --help${NC}"
echo -e "${CYAN}======================================================${NC}"
