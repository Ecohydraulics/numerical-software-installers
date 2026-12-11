#!/usr/bin/env bash
# aXqua's changes to TELEMAC and the build of TELEMAC for the GPU, sourced by the TELEMAC
# installers of this repository (ubuntu24-mint22, debian12).
#
# Copyright (C) 2026 Sebastian Schwindt
#
# This script is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation, either
# version 3 of the License, or, at your option, any later version. It is distributed in
# the hope that it will be useful, but WITHOUT ANY WARRANTY; see the GNU General Public
# License for more details.
#
# What it adds to an installation of TELEMAC v9.1.2, by default:
#   1. aXqua's changes (axqua-fv-v9.1.2.patch): finite volumes with every turbulence model
#      and with wall friction, the finite-volume kernels for the GPU, a partition-
#      independent TBORD in TELEMAC-3D, and the build with nvfortran and amdflang.
#   2. A second build of TELEMAC for the graphics card (builds/<name>-gpu, environment
#      script configs/pysource.<name>-gpu.sh), when an NVIDIA or AMD graphics card and
#      a compiler for it are found: the NVIDIA HPC SDK (nvfortran) or AMD's amdflang.
#      Nothing of NVIDIA or AMD is installed here: the compiler is the user's.
#
# The build for the processor cores stays the default: TELEMAC computes there, in
# parallel, unless a run is started with the environment script for the GPU (in aXqua:
# a case with telemac.device: gpu).
#
# Options (read by axqua_parse_arg):
#   --stock            TELEMAC as released: no changes of aXqua, no build for the GPU
#   --fv-patch FILE    apply FILE instead of the patch next to this script
#   --gpu MODE         auto (default): build for the GPU when a graphics card and its
#                      compiler are found; nvidia, amd: build for it or stop; off: never
#   --no-gpu           the same as --gpu off
#   --nvhpc DIR        the folder of the NVIDIA HPC SDK (default: searched)
#   --amdflang DIR     the folder of AMD's amdflang (default: searched)
#   --gpu-arch ARCH    the GPU to build for, cc86 (NVIDIA) or gfx1100 (AMD); default:
#                      read from the graphics card
#   --gpu-only         build only the GPU variant into an existing installation (after
#                      the compiler was installed later)

AXQUA_HELPER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STOCK=0
FV_PATCH=""
GPU_MODE="auto"
NVHPC_DIR=""
AMDFLANG_DIR=""
GPU_ARCH=""
GPU_ONLY=0
AXQUA_SHIFT=0
PATCH_STATE="not applied"
GPU_STATE="not built"
GPU_NOTE=""
GPU_SCRIPT=""

axqua_usage() {
  cat <<'EOF'

aXqua's changes and the build for the GPU (default: both, the GPU build when a graphics
card and its compiler are found):
  --stock                TELEMAC as released, without aXqua's changes and without the
                         build for the GPU
  --fv-patch FILE        Apply FILE instead of telemac-axqua/axqua-fv-<tag>.patch
  --gpu MODE             auto (default), nvidia, amd or off
  --no-gpu               The same as --gpu off
  --nvhpc DIR            Folder of the NVIDIA HPC SDK (default: searched in
                         ~/opt/nvidia/hpc_sdk, ~/nvidia/hpc_sdk, /opt/nvidia/hpc_sdk)
  --amdflang DIR         Folder of AMD's amdflang (default: searched in ~/opt/amd,
                         /opt/rocm)
  --gpu-arch ARCH        cc86 (NVIDIA) or gfx1100 (AMD); default: read from the card
  --gpu-only             Build only the GPU variant into an existing installation
EOF
}

# Reads one option of this helper at the head of "$@"; sets AXQUA_SHIFT to the number of
# words it took (0: not an option of this helper).
axqua_parse_arg() {
  AXQUA_SHIFT=1
  case "$1" in
    --stock) STOCK=1 ;;
    --no-gpu) GPU_MODE="off" ;;
    --gpu-only) GPU_ONLY=1 ;;
    --fv-patch|--gpu|--nvhpc|--amdflang|--gpu-arch)
      [ "$#" -ge 2 ] || die "$1 requires a value"
      AXQUA_SHIFT=2
      case "$1" in
        --fv-patch) FV_PATCH="$2" ;;
        --gpu)
          case "$2" in auto|nvidia|amd|off) GPU_MODE="$2" ;;
            *) die "--gpu takes auto, nvidia, amd or off, not '$2'" ;; esac ;;
        --nvhpc) NVHPC_DIR="$2" ;;
        --amdflang) AMDFLANG_DIR="$2" ;;
        --gpu-arch)
          case "$2" in cc[0-9][0-9]|cc[0-9][0-9][0-9]|gfx[0-9]*) GPU_ARCH="$2" ;;
            *) die "--gpu-arch is cc86 (NVIDIA) or gfx1100 (AMD), not '$2'" ;; esac ;;
      esac ;;
    *) AXQUA_SHIFT=0 ;;
  esac
}

# ---- aXqua's changes ------------------------------------------------------------------
axqua_apply_patch() {
  local home="$1" tag="$2"
  if [ "$STOCK" -eq 1 ]; then
    PATCH_STATE="not applied (--stock): TELEMAC as released"
    return 0
  fi
  local patch="${FV_PATCH:-${AXQUA_HELPER_DIR}/axqua-fv-${tag}.patch}"
  if [ ! -f "$patch" ]; then
    warn "aXqua's changes are made for TELEMAC v9.1.2; ${tag} is installed as released."
    PATCH_STATE="not applied: there are none for ${tag}"
    STOCK=1
    return 0
  fi
  local rc=0
  (
    cd "$home"
    if git apply -R --check "$patch" >/dev/null 2>&1; then exit 3; fi
    git apply --check "$patch" >/dev/null 2>&1 || exit 4
    git apply --whitespace=nowarn "$patch"
  ) || rc=$?
  case "$rc" in
    0) PATCH_STATE="applied ($(basename "$patch"))"
       log "aXqua's changes applied to TELEMAC: ${patch}" ;;
    3) PATCH_STATE="applied (found in the sources already)"
       log "aXqua's changes are in the sources already." ;;
    4) warn "aXqua's changes do not apply to ${home} (other changes in its sources?);"
       warn "TELEMAC is built as it is, without them and without the build for the GPU."
       PATCH_STATE="NOT applied: the sources in ${home} differ from ${tag}"
       STOCK=1 ;;
    *) die "applying ${patch} failed (exit ${rc})" ;;
  esac
}

# ---- the graphics card ----------------------------------------------------------------
# nvidia, amd, intel, other or none. An NVIDIA card counts before an AMD one, both before
# a graphics unit of the processor. WSL 2 shows no PCI devices: there /dev/dxg and the
# nvidia-smi of Windows tell an NVIDIA card.
axqua_gpu_vendor() {
  local dev found=""
  for dev in /sys/bus/pci/devices/*; do
    [ -r "${dev}/class" ] || continue
    case "$(cat "${dev}/class")" in 0x0300*|0x0302*|0x0380*) ;; *) continue ;; esac
    case "$(cat "${dev}/vendor" 2>/dev/null)" in
      0x10de) echo nvidia; return 0 ;;
      0x1002) found="amd" ;;
      0x8086) [ -n "$found" ] || found="intel" ;;
      *)      [ -n "$found" ] || found="other" ;;
    esac
  done
  if [ -z "$found" ] && [ -e /dev/dxg ]; then
    if [ -x /usr/lib/wsl/lib/nvidia-smi ]; then echo nvidia; return 0; fi
    found="other"
  fi
  echo "${found:-none}"
}

_axqua_smi() {
  if command -v nvidia-smi >/dev/null 2>&1; then echo nvidia-smi
  elif [ -x /usr/lib/wsl/lib/nvidia-smi ]; then echo /usr/lib/wsl/lib/nvidia-smi
  fi
}

# The architecture to build for: cc86 from nvidia-smi, gfx1100 from the KFD topology.
axqua_gpu_arch() {
  local vendor="$1"
  if [ -n "$GPU_ARCH" ]; then echo "$GPU_ARCH"; return 0; fi
  if [ "$vendor" = nvidia ]; then
    local smi cap
    smi="$(_axqua_smi)"
    [ -n "$smi" ] || return 1
    cap="$("$smi" --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -n 1 | tr -d ' .')"
    [ -n "$cap" ] && echo "cc${cap}"
  else
    local props v
    for props in /sys/class/kfd/kfd/topology/nodes/*/properties; do
      [ -r "$props" ] || continue
      v="$(awk '$1 == "gfx_target_version" {print $2}' "$props")"
      [ -n "$v" ] && [ "$v" -gt 0 ] || continue
      printf 'gfx%d%d%x\n' $((v / 10000)) $((v / 100 % 100)) $((v % 100))
      return 0
    done
    return 1
  fi
}

# The version folder of the NVIDIA HPC SDK (holding compilers/bin/nvfortran), newest first.
axqua_find_nvhpc() {
  local r f roots
  # a folder that was named is the only one looked in
  if [ -n "$NVHPC_DIR" ]; then roots=("$NVHPC_DIR")
  else roots=(${NVHPC_ROOT:+"$NVHPC_ROOT"} "$HOME/opt/nvidia/hpc_sdk" "$HOME/nvidia/hpc_sdk" "/opt/nvidia/hpc_sdk")
  fi
  for r in "${roots[@]}"; do
    [ -d "$r" ] || continue
    # the real version folders: the SDK links its year (2025) to its version (25.11)
    f="$(find "$r" -maxdepth 6 -path '*/compilers/bin/nvfortran' \( -type f -o -type l \) 2>/dev/null \
         | while IFS= read -r x; do (cd "${x%/compilers/bin/nvfortran}" && pwd -P); done \
         | sort -V -u | tail -n 1)"
    if [ -n "$f" ]; then echo "$f"; return 0; fi
  done
  return 1
}

# The folder of amdflang (holding bin/amdflang), newest first.
axqua_find_amdflang() {
  local r f roots
  if [ -n "$AMDFLANG_DIR" ]; then roots=("$AMDFLANG_DIR")
  else roots=("$HOME/opt/amd" "/opt/rocm")
  fi
  for r in "${roots[@]}"; do
    [ -d "$r" ] || continue
    f="$(find "$r" -maxdepth 4 -path '*/bin/amdflang' \( -type f -o -type l \) 2>/dev/null \
         | while IFS= read -r x; do (cd "${x%/bin/amdflang}" && pwd -P); done \
         | sed 's|/llvm$||; s|/lib$||' | sort -V -u | tail -n 1)"
    if [ -n "$f" ]; then echo "$f"; return 0; fi
  done
  return 1
}

# Why the GPU build is not made: told to the user at the end, with what to do.
_axqua_without_gpu() {
  local why="$1" note="${2:-}"
  GPU_STATE="not built: ${why}"
  GPU_NOTE="$note"
  if [ "$GPU_MODE" = nvidia ] || [ "$GPU_MODE" = amd ]; then
    axqua_report
    die "the build for the GPU was asked for (--gpu ${GPU_MODE}): ${why}"
  fi
}

_axqua_compiler_note() {
  local vendor="$1" pysource="$2"
  if [ "$vendor" = nvidia ]; then
    echo "This computer has an NVIDIA graphics card. To compute TELEMAC's finite volumes on it,
install the NVIDIA HPC SDK into a folder of your own (in aXqua: Install, GPU compiler, or
'axqua install gpu-compiler'; by hand: https://developer.nvidia.com/hpc-sdk-downloads),
then build the GPU variant: run this installer again with --gpu-only [--nvhpc <folder>]."
  else
    echo "This computer has an AMD graphics card. To compute TELEMAC's finite volumes on it,
install AMD's amdflang into a folder of your own (in aXqua: Install, GPU compiler, or
'axqua install gpu-compiler'; by hand: https://repo.radeon.com/rocm/misc/flang/),
then build the GPU variant: run this installer again with --gpu-only [--amdflang <folder>]."
  fi
}

# ---- the build for the GPU ------------------------------------------------------------
# axqua_build_gpu HOMETEL BUILD_NAME SCRIPT_NAME: builds HOMETEL/builds/BUILD_NAME-gpu and
# writes HOMETEL/configs/pysource.SCRIPT_NAME-gpu.sh.
axqua_build_gpu() {
  local home="$1" name="$2" script_name="$3"
  if [ "$GPU_MODE" = off ]; then
    GPU_STATE="not built (--gpu off)"
    return 0
  fi
  if [ "$STOCK" -eq 1 ]; then
    _axqua_without_gpu "TELEMAC without aXqua's changes has no kernels for the GPU"
    return 0
  fi
  if [ ! -f "${home}/sources/telemac2d/fv_gpu.f" ]; then
    _axqua_without_gpu "the sources in ${home} have no kernels for the GPU"
    return 0
  fi
  local vendor="$GPU_MODE"
  [ "$vendor" = auto ] && vendor="$(axqua_gpu_vendor)"
  case "$vendor" in
    nvidia|amd) ;;
    intel) _axqua_without_gpu "the graphics unit of this computer (Intel) has no compiler for TELEMAC's GPU kernels"; return 0 ;;
    other) _axqua_without_gpu "the graphics card of this computer is neither NVIDIA nor AMD"; return 0 ;;
    *) _axqua_without_gpu "no graphics card found"; return 0 ;;
  esac
  # The driver of the card: an administrator's matter, checked, never installed.
  if [ "$vendor" = nvidia ]; then
    local smi; smi="$(_axqua_smi)"
    if [ -z "$smi" ] || ! "$smi" -L >/dev/null 2>&1; then
      _axqua_without_gpu "the NVIDIA graphics card has no working NVIDIA driver (nvidia-smi does not answer)" \
        "The driver of the graphics card is installed by an administrator (the open nouveau driver cannot compute)."
      return 0
    fi
  elif [ ! -e /dev/kfd ]; then
    _axqua_without_gpu "the AMD graphics card cannot compute: /dev/kfd is missing (amdgpu driver)" \
      "The amdgpu driver with its compute part (KFD) is installed by an administrator."
    return 0
  fi
  local root="" arch=""
  if [ "$vendor" = nvidia ]; then root="$(axqua_find_nvhpc || true)"; else root="$(axqua_find_amdflang || true)"; fi
  if [ -z "$root" ]; then
    _axqua_without_gpu "no compiler for the ${vendor} graphics card found" "$(_axqua_compiler_note "$vendor")"
    return 0
  fi
  arch="$(axqua_gpu_arch "$vendor" || true)"
  if [ -z "$arch" ]; then
    _axqua_without_gpu "the architecture of the ${vendor} graphics card cannot be read" \
      "Name it with --gpu-arch (cc86 for an NVIDIA RTX 30 series card, gfx1100 for an AMD RX 7900)."
    return 0
  fi

  local build="${home}/builds/${name}-gpu"
  local pysource="${home}/configs/pysource.${script_name}-gpu.sh"
  local mpi="" fc cc flags use_mpi
  if [ "$vendor" = nvidia ]; then
    mpi="${root}/comm_libs/mpi"
    [ -x "${mpi}/bin/mpif90" ] || mpi="$(ls -d "${root}"/comm_libs/*/openmpi*/latest 2>/dev/null | head -n 1)"
    fc="${root}/compilers/bin/nvfortran"; cc="${root}/compilers/bin/nvc"
    flags="-mp=gpu -gpu=${arch}"
    if [ -n "$mpi" ] && [ -x "${mpi}/bin/mpif90" ]; then use_mpi=ON; else use_mpi=OFF; mpi=""; fi
  else
    # AMD's drop of amdflang brings no MPI: the build for an AMD card computes on one process.
    fc="${root}/bin/amdflang"; cc="${root}/bin/amdclang"
    flags="-fopenmp --offload-arch=${arch}"
    use_mpi=OFF
  fi
  log "Building TELEMAC for the ${vendor} graphics card (${arch}) with ${fc} into ${build} ..."
  axqua_write_gpu_pysource "$pysource" "$vendor" "$arch" "$root" "$mpi" "${name}-gpu"

  local jobs; jobs="$(nproc 2>/dev/null || echo 4)"
  [ "$jobs" -gt 4 ] && jobs=4    # the offload compilers need much memory per process
  local rc=0
  bash -c "
    set -euo pipefail
    source \"${pysource}\" >/dev/null
    cmake -S \"${home}\" -B \"${build}\" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_Fortran_COMPILER=\"${fc}\" -DCMAKE_C_COMPILER=\"${cc}\" \
      -DCMAKE_Fortran_FLAGS=\"${flags}\" -DUSE_MPI:BOOL=${use_mpi} \
      ${mpi:+-DMPI_Fortran_COMPILER=\"${mpi}/bin/mpif90\"} \
      -DUSE_MED:BOOL=OFF -DUSE_MUMPS:BOOL=OFF -DUSE_AED2:BOOL=OFF -DUSE_GOTM:BOOL=OFF
    cmake --build \"${build}\" -j ${jobs}
  " || rc=$?
  local lib="${build}/lib/libtelemac2d.so"
  if [ "$rc" -ne 0 ] || [ ! -x "${build}/bin/telemac2d" ] || [ ! -f "$lib" ]; then
    GPU_SCRIPT=""
    rm -f "$pysource"
    _axqua_without_gpu "the build for the GPU failed (exit ${rc}); see the messages above" \
      "The build for the processor cores is complete and unaffected."
    return 0
  fi
  if ! grep -a -q -e 'nvkernel_' -e '__omp_offloading_' "$lib"; then
    rm -f "$pysource"
    _axqua_without_gpu "the compiler built no kernels for the GPU into ${lib}"
    return 0
  fi
  GPU_SCRIPT="$pysource"
  GPU_STATE="built for the ${vendor} graphics card (${arch}) in ${build}; environment script ${pysource}"
  if [ "$use_mpi" = OFF ]; then
    GPU_NOTE="This build has no MPI: every run with it computes on one process."
  fi
  log "TELEMAC for the GPU built: ${build}"
}

axqua_write_gpu_pysource() {
  local file="$1" vendor="$2" arch="$3" root="$4" mpi="$5" build_name="$6"
  mkdir -p "$(dirname "$file")"
  cat > "$file" <<EOF
#!/usr/bin/env bash
# TELEMAC with aXqua's finite-volume kernels on the ${vendor} graphics card (${arch}),
# written by the TELEMAC installer. The build for the processor cores has its own
# environment script next to this one and stays the default: aXqua uses this one only for
# a case with telemac.device: gpu.
#
# At run time: AXQUA_FV_GPU=0 turns the kernels off; AXQUA_FV_GPU=host asks for the
# processor (nvfortran also needs OMP_TARGET_OFFLOAD=DISABLED). The kernels compute in a
# run on one process with the HLLC scheme and hydrostatic reconstruction 1.
_AXQUA_GPU_VENDOR="${vendor}"
_AXQUA_COMPILER_ROOT="${root}"
_AXQUA_MPI_ROOT="${mpi}"
_AXQUA_BUILD_NAME="${build_name}"
EOF
  cat >> "$file" <<'EOF'

_THIS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HOMETEL="$(cd "${_THIS_DIR}/.." && pwd)"
export SOURCEFILE="${_THIS_DIR}"
export BUILD_TYPE="Release"
export BUILD_DIR="${HOMETEL}/builds/${_AXQUA_BUILD_NAME}"

: "${LD_LIBRARY_PATH:=}"
: "${PYTHONPATH:=}"
_bins=("${HOMETEL}/scripts/python3" "${HOMETEL}/scripts/unix" "${BUILD_DIR}/bin")
_libs=("${BUILD_DIR}/lib")
if [ "${_AXQUA_GPU_VENDOR}" = nvidia ]; then
  [ -n "${_AXQUA_MPI_ROOT}" ] && _bins+=("${_AXQUA_MPI_ROOT}/bin") && _libs+=("${_AXQUA_MPI_ROOT}/lib")
  _bins+=("${_AXQUA_COMPILER_ROOT}/compilers/bin")
  _libs+=("${_AXQUA_COMPILER_ROOT}/compilers/lib" "${_AXQUA_COMPILER_ROOT}/cuda/lib64")
  export NVHPC_HOME="${_AXQUA_COMPILER_ROOT}"
  export FC=nvfortran CC=nvc
  if [ -n "${_AXQUA_MPI_ROOT}" ]; then
    export MPI_ROOT="${_AXQUA_MPI_ROOT}"
    export MPIRUN="${_AXQUA_MPI_ROOT}/bin/mpirun"
  fi
else
  _bins+=("${_AXQUA_COMPILER_ROOT}/bin")
  _libs+=("${_AXQUA_COMPILER_ROOT}/lib" "${_AXQUA_COMPILER_ROOT}/lib/llvm/lib")
  export AMD_FLANG_ROOT="${_AXQUA_COMPILER_ROOT}"
  export FC=amdflang CC=amdclang
fi
for _d in "${_bins[@]}"; do
  [ -d "${_d}" ] || continue
  case ":${PATH}:" in *:"${_d}":*) ;; *) export PATH="${_d}:${PATH}";; esac
done
for _d in "${_libs[@]}"; do
  [ -d "${_d}" ] || continue
  case ":${LD_LIBRARY_PATH}:" in *:"${_d}":*) ;; *) export LD_LIBRARY_PATH="${_d}:${LD_LIBRARY_PATH}";; esac
done
for _d in "${HOMETEL}/scripts/python3" "${BUILD_DIR}/lib"; do
  [ -d "${_d}" ] || continue
  case ":${PYTHONPATH}:" in *:"${_d}":*) ;; *) export PYTHONPATH="${_d}:${PYTHONPATH}";; esac
done
unset _bins _libs _d
export METIS_ROOT="/usr"
export PYTHONUNBUFFERED="1"
# nvfortran keeps large arrays on the stack: the usual 8 MB stop TELEMAC while it reads
# its steering file
ulimit -s unlimited 2>/dev/null || ulimit -s 1048576 2>/dev/null || true
echo "TELEMAC set for the GPU (${_AXQUA_GPU_VENDOR}): HOMETEL='${HOMETEL}', BUILD_DIR='${BUILD_DIR}'"
EOF
  chmod +x "$file"
}

# ---- what the user is told at the end -------------------------------------------------
axqua_report() {
  echo
  echo "aXqua's changes to TELEMAC (finite volumes with every turbulence model and wall"
  echo "friction, kernels for the GPU): ${PATCH_STATE}"
  echo "Build for the GPU: ${GPU_STATE}"
  [ -n "$GPU_NOTE" ] && echo "$GPU_NOTE"
  echo "TELEMAC computes on the processor cores, in parallel, by default. The build for the"
  echo "GPU is used only when its environment script is sourced (in aXqua: a case with"
  echo "telemac.device: gpu)."
  return 0
}
