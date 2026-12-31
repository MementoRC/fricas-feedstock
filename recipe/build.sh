#!/bin/bash

set -ex

# SBCL-generated lisp executables reference libzstd via @rpath and is used in the build process; ensure it's findable
export DYLD_FALLBACK_LIBRARY_PATH="$PREFIX/lib${DYLD_FALLBACK_LIBRARY_PATH:+:$DYLD_FALLBACK_LIBRARY_PATH}"
export LD_LIBRARY_PATH="$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

if [[ $target_platform == win-* ]]; then
  export PREFIX=${PREFIX}/Library
fi

if [[ $target_platform == win-* ]]; then
  if [[ $target_platform == win-arm64 ]]; then
    # zig toolchain: CC from the vs stdlib is cl.exe and no AR/RANLIB are set.
    if [[ -z ${ZIG_CC:-} ]]; then
      echo "ERROR: ZIG_CC is empty; the zig activation did not run" >&2
      exit 1
    fi
    export CC="${ZIG_CC//\\//}"
    zig_ar="${CC%-cc.exe}-ar.exe"
    zig_ranlib="${CC%-cc.exe}-ranlib.exe"
    if [[ -f $zig_ar && -f $zig_ranlib ]]; then
      AR="$zig_ar"
      RANLIB="$zig_ranlib"
    else
      if command -v zig > /dev/null 2>&1; then
        zig_bin=zig
      elif [[ -f "$BUILD_PREFIX/Library/bin/zig.exe" ]]; then
        zig_bin="$BUILD_PREFIX/Library/bin/zig.exe"
      else
        echo "ERROR: zig not found on PATH or in $BUILD_PREFIX/Library/bin" >&2
        exit 1
      fi
      mkdir -p "$SRC_DIR/zig-tools"
      printf '#!/bin/bash\nexec "%s" ar "$@"\n' "$zig_bin" > "$SRC_DIR/zig-tools/ar"
      printf '#!/bin/bash\nexec "%s" ranlib "$@"\n' "$zig_bin" > "$SRC_DIR/zig-tools/ranlib"
      chmod +x "$SRC_DIR/zig-tools/ar" "$SRC_DIR/zig-tools/ranlib"
      export PATH="$SRC_DIR/zig-tools:$PATH"
      AR=ar
      RANLIB=ranlib
    fi
    export AR RANLIB
    echo "win-arm64 toolchain: CC=$CC AR=$AR RANLIB=$RANLIB"
  fi

  # On Windows, build a standalone FRICASsys.exe (no --enable-lisp-core)
  # because SBCL can't resolve MSYS2-style paths for .core files.
  ./configure --prefix="$PREFIX" --with-lisp=sbcl
  # Skip contrib: the emacs contrib invokes FRICASsys which cannot resolve
  # MSYS2-style paths (/d/bld/...) for its .core file.
  make all-src
  # command.list generation silently fails on Windows because interpsys
  # can't resolve MSYS2 paths in ")read /d/bld/.../gen-cpl.lisp".
  for d in target/*/lib; do
    [ -d "$d" ] && touch "$d/command.list"
  done
  make install-src

  target_dirs=("$PREFIX"/lib/fricas/target/*)
  if [[ ${#target_dirs[@]} -ne 1 || ! -d ${target_dirs[0]} ]]; then
    echo "ERROR: expected exactly one entry under $PREFIX/lib/fricas/target/, found: ${target_dirs[*]}" >&2
    exit 1
  fi
  FRICAS_TARGET="${target_dirs[0]}"
  FRICAS_TRIPLE="$(basename "$FRICAS_TARGET")"

  # Copy FRICASsys.exe to fricas.exe so it can be invoked directly
  # (using a .bat wrapper is problematic because batch scripts require
  # "call fricas" instead of just "fricas").
  cp "$FRICAS_TARGET/bin/FRICASsys.exe" "$PREFIX/bin/fricas.exe"

  # Create activation scripts that set the FRICAS environment variable.
  # Use the root prefix (without /Library) since conda looks for
  # activation scripts at $CONDA_PREFIX/etc/conda/activate.d/.
  ACTIVATE_DIR="${PREFIX%/Library}/etc/conda/activate.d"
  DEACTIVATE_DIR="${PREFIX%/Library}/etc/conda/deactivate.d"
  mkdir -p "$ACTIVATE_DIR" "$DEACTIVATE_DIR"

  cat > "$ACTIVATE_DIR/fricas-activate.bat" << EOF
@echo off
set "FRICAS=%CONDA_PREFIX%\Library\lib\fricas\target\\${FRICAS_TRIPLE}"
EOF

  cat > "$ACTIVATE_DIR/fricas-activate.ps1" << EOF
\$env:FRICAS = "\$env:CONDA_PREFIX\Library\lib\fricas\target\\${FRICAS_TRIPLE}"
EOF

  cat > "$DEACTIVATE_DIR/fricas-deactivate.bat" << 'EOF'
@echo off
set "FRICAS="
EOF

  cat > "$DEACTIVATE_DIR/fricas-deactivate.ps1" << 'EOF'
Remove-Item Env:\FRICAS -ErrorAction SilentlyContinue
EOF
else
  # On Unix, use --enable-lisp-core to avoid macOS codesign issues.
  if [[ ${target_platform} == linux-riscv64 ]]; then
    echo "=== riscv64 host probe ==="
    uname -m || true
    nproc || true
    grep -E '^(MemTotal|MemAvailable):' /proc/meminfo || true
    ls /proc/sys/fs/binfmt_misc 2>/dev/null || true
    echo "=== end riscv64 host probe ==="
  fi

  ./configure --prefix="$PREFIX" --with-lisp=sbcl --enable-lisp-core

  if [[ ${target_platform} == linux-riscv64 ]]; then
    # Lower the sbcl heap on riscv64 (configure sets 4096).
    heap_files=$(grep -rlF --exclude-dir=.git -- '--dynamic-space-size 4096' . || true)
    if [[ -n ${heap_files} ]]; then
      echo "dynamic-space-size 4096 found in:"
      echo "${heap_files}"
      echo "${heap_files}" | xargs sed -i 's/--dynamic-space-size 4096/--dynamic-space-size 2048/g'
    else
      echo "note: no files with --dynamic-space-size 4096 found"
    fi
  fi

  make
  make install
fi
