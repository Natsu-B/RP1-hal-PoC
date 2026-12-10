#!/usr/bin/env bash
set -euo pipefail

ROOT="${CM5_HACK_ROOT:-/opt/rpi-cm5-hack}"
DEV_ROOT="${CM5_DEV_ROOT:-/dev}"
ART="$ROOT/artifacts/20260830-204958-rp1-exclusive-shsram-canonical-difftgt-str-interposed"
TFTP="${CM5_TFTP_ROOT:-$ROOT/tftpboot}"
TFTP_NAMES=(RP1.elf kernel_2712.img linux_2712.img initramfs_2712 config.txt)
MODE="${1:-}"
RUN="$ART/$MODE"
FEATURE=exclusive-shsram-canonical-difftgt-str-interposed
RUNNER=$(readlink -f -- "$0")

EXPERIMENT_VALIDATOR="$ART/hardware/validate-canonical-difftgt-str-interposed-hardware.py"
RECORD_VALIDATOR="$ART/hardware/validate-canonical-difftgt-str-interposed-record.py"
STATIC_VALIDATOR="$ART/static/validate-canonical-difftgt-str-interposed-elf.sh"
DUMP_STATIC_VALIDATOR="$ART/static/validate-exc2-dump160-elf.py"
SOURCE_REPO="/home/hotaru/RP1-hal-PoC-rp1-exclusive-shsram-canonical-difftgt-str-interposed-20260830-204958"
DUMP_SOURCE_REPO="$ART/source/dump160"
COMMON_VALIDATOR="$ART/hardware/validate-common-fatal-only.py"
BASELINE_VALIDATOR="$ART/hardware/validate-exclusive-shsram-canonical-difftgt-baseline.py"
CM5CTL="$ROOT/scripts/cm5ctl.py"
CAPTURE_UART="$ROOT/scripts/capture-uart.sh"
SNAPSHOT_TOOL="$ROOT/tools/rp1_debug_snapshot.py"
SYSTEMCTL="${CM5_SYSTEMCTL:-systemctl}"
NETBOOT_SERVICE=rpi5-netboot-dnsmasq.service
NETBOOT_CONF="$ROOT/dnsmasq/rpi5-netboot.conf"

BASE_RP1="$ROOT/artifacts/20260826-103113-rp1-timer-intf2-clear-contract/build/baseline/RP1.elf"
BASE_KERNEL="$ROOT/artifacts/20260826-103113-rp1-timer-intf2-clear-contract/build/baseline/kernel_2712.img"
CAND_RP1="$ART/build/RP1-exclusive-shsram-canonical-difftgt-str-interposed.elf"
CAND_KERNEL="$ART/build/kernel_2712-exc2-dump160.img"
CAND_KERNEL_ELF="$ART/build/rp1_chainboot_poc-exc2-dump160.elf"

EXPECT_ORIG_RP1=bccc966c151fb5f012dc5740328b704ba959e48f19a8daf3052709ade154c72b
EXPECT_ORIG_KERNEL=7abb3b0bec5535f5be18831dbce045569b83509372bc20c3ee9faf8637c0eac7
EXPECT_ORIG_LINUX=c194093a665071826ff94fb014b574de8ad896584b7317bbeafefe94154b0b44
EXPECT_ORIG_INITRAMFS=0fa7f7a1d7aedd82a3309e789e2a81e6d7f74d3f161b2ddeacbc8898b910ffa9
EXPECT_CONFIG=052f80427459c549f266a8cd16aaf32970ea8d3ce5b58bd69926e9a5fcd90732
EXPECT_ACTIVE_ROOT_CONF_SHA=807c6f0045ea5e4f20b796fec4eb1ff0ee8f790d1fc7fb1a8c51428a698c7396
EXPECT_BASE_RP1=9d1ac15360bb7290e42655743a301a89b4284e2194c9a97d6b3f55c58a8c46e3
EXPECT_BASE_KERNEL=ea05d82b28843a2116f5621fd19fac9b1684ef7146f577d76cefe4c0367af3ff
EXPECT_CAND_RP1=6c128b59bfb77314b66c1435215d93896179db95584a6ac306e7ac2a33029c43
EXPECT_CAND_KERNEL=005e6c025a19bdabe7478c3e2f8e48bc4321adca3343a2ede6e9ce0c40f89375
EXPECT_CAND_KERNEL_ELF=2b58ce6fda65f4d6a267f7b138658a0862ff99ef87744c4732d8706ca35718dc
EXPECT_BASE_RP1_SIZE=98388
EXPECT_BASE_KERNEL_SIZE=219049
EXPECT_CAND_RP1_SIZE=96960
EXPECT_CAND_KERNEL_SIZE=305305
EXPECT_CAND_KERNEL_ELF_SIZE=11945936
EXPECT_SELECTED_INPUTS=26

POSITIVE_RECEIPT_ZERO="result=pass validation=exc2-hardware status=EXC2_ZERO"
POSITIVE_RECEIPT_FAIL="result=pass validation=exc2-hardware status=EXC2_FAIL"
POSITIVE_RECEIPT_SFX="result=pass validation=exc2-hardware status=EXC2_SFX"

ESP32="$DEV_ROOT/esp32-control"
UART0="$DEV_ROOT/cm5-uart0"
UART10="$DEV_ROOT/cm5-uart10"
debug_pid=
SELFTEST_TMP=

die() { echo "$*" >&2; exit 78; }
sha_value() { sha256sum "$1" | awk '{print $1}'; }
require_file() { [[ -f "$1" && ! -L "$1" && -s "$1" ]] || die "missing/unsafe file: $1"; }
make_tmp_file() { mkdir -p "$ART/static/tmp"; mktemp --tmpdir="$ART/static/tmp" selected-inputs.XXXXXX; }
cleanup_selftest() { [[ -z "$SELFTEST_TMP" ]] || rm -rf -- "$SELFTEST_TMP"; }

require_hash() {
    local path=$1 want=$2 label=$3 got
    require_file "$path"
    got=$(sha_value "$path")
    [[ "$got" == "$want" ]] || die "$label hash mismatch: $got"
}

require_size() {
    local path=$1 want=$2 label=$3 got
    got=$(stat -c %s "$path")
    [[ "$got" == "$want" ]] || die "$label size mismatch: $got"
}

build_selected_inputs() {
    SELECTED_INPUTS=(
        "$RUNNER" "$EXPERIMENT_VALIDATOR" "$RECORD_VALIDATOR" "$STATIC_VALIDATOR" "$DUMP_STATIC_VALIDATOR"
        "$SOURCE_REPO/examples/minimal/Cargo.toml"
        "$SOURCE_REPO/examples/minimal/src/main.rs"
        "$SOURCE_REPO/examples/minimal/src/exclusive_shsram_canonical_difftgt_str_interposed.rs"
        "$DUMP_SOURCE_REPO/rp1_chainboot_poc/src/main.rs"
        "$DUMP_SOURCE_REPO/rp1_chainboot_poc/src/rp1_debug_stub.rs"
        "$COMMON_VALIDATOR" "$BASELINE_VALIDATOR" "$CM5CTL" "$CAPTURE_UART" "$SNAPSHOT_TOOL" "$NETBOOT_CONF"
        "$BASE_RP1" "$BASE_KERNEL" "$CAND_RP1" "$CAND_KERNEL" "$CAND_KERNEL_ELF"
    )
    local name
    for name in "${TFTP_NAMES[@]}"; do
        SELECTED_INPUTS+=("$TFTP/$name")
    done
}

require_selected_inputs() {
    local path
    build_selected_inputs
    [[ "${#SELECTED_INPUTS[@]}" -eq "$EXPECT_SELECTED_INPUTS" ]] || die "selected input count mismatch: ${#SELECTED_INPUTS[@]}"
    for path in "${SELECTED_INPUTS[@]}"; do
        [[ "$path" == /* ]] || die "selected input path is not absolute: $path"
        require_file "$path"
    done
}

require_empty_stage_dir() {
    [[ "$RUN" == "$ART"/preflight || "$RUN" == "$ART"/commissioning || "$RUN" == "$ART"/run-01 || "$RUN" == "$ART"/run-02 || "$RUN" == "$ART"/final-baseline ]] ||
        die "unsafe run dir: $RUN"
    [[ -d "$RUN" && ! -L "$RUN" ]] || die "missing phase dir: $RUN"
    [[ -z "$(find "$RUN" -mindepth 1 -maxdepth 1 -print -quit)" ]] || die "phase dir is not empty: $RUN"
}

selected_inputs_unchanged() {
    local previous=$1 tmp rc
    tmp=$(make_tmp_file)
    sha256sum "${SELECTED_INPUTS[@]}" >"$tmp"
    cmp -s -- "$tmp" "$previous/selected-inputs.sha256"
    rc=$?
    rm -f -- "$tmp"
    return "$rc"
}

restore_receipt_ok() {
    local previous=$1 exit_code=$2
    rg -qx "result=pass rp1_final=$EXPECT_ORIG_RP1 kernel_final=$EXPECT_ORIG_KERNEL linux_final=$EXPECT_ORIG_LINUX initramfs_final=$EXPECT_ORIG_INITRAMFS config_final=$EXPECT_CONFIG config_rp1_final=absent exit=$exit_code" "$previous/tftp-restore.txt"
}

require_selected_artifacts() {
    local previous=$1 label=$2 rp1=$3 kernel=$4
    rg -qx "mode=$label" "$previous/selected-artifacts.txt" &&
    rg -qx "rp1=$rp1" "$previous/selected-artifacts.txt" &&
    rg -qx "kernel=$kernel" "$previous/selected-artifacts.txt" &&
    rg -qx 'linux=unchanged' "$previous/selected-artifacts.txt" &&
    rg -qx 'initramfs=unchanged' "$previous/selected-artifacts.txt" &&
    rg -qx 'config_rp1=absent' "$previous/selected-artifacts.txt" &&
    rg -qx "feature=$FEATURE" "$previous/selected-artifacts.txt"
}

require_baseline_stage() {
    local label=$1 previous
    previous="$ART/$label"
    [[ -d "$previous" && ! -L "$previous" ]] || die "missing predecessor: $label"
    selected_inputs_unchanged "$previous" || die "selected-inputs changed since $label"
    require_selected_artifacts "$previous" "$label" "$BASE_RP1" "$BASE_KERNEL" || die "bad selected-artifacts for $label"
    [[ "$(cat "$previous/debug-run.exit-code")" == 0 ]] || die "$label debug-run failed"
    [[ "$(cat "$previous/fatal-validator.exit-code")" == 0 ]] || die "$label fatal validator failed"
    [[ "$(cat "$previous/validator.exit-code")" == 0 ]] || die "$label validator failed"
    rg -q '^result=pass validation=baseline\b' "$previous/validator.txt" || die "$label baseline receipt mismatch"
    restore_receipt_ok "$previous" 0 || die "$label restore receipt mismatch"
}

candidate_stage_class() {
    local label=$1 previous
    previous="$ART/$label"
    [[ -d "$previous" && ! -L "$previous" ]] || die "missing predecessor: $label"
    selected_inputs_unchanged "$previous" || die "selected-inputs changed since $label"
    require_selected_artifacts "$previous" "$label" "$CAND_RP1" "$CAND_KERNEL" || die "bad selected-artifacts for $label"
    [[ "$(cat "$previous/debug-run.exit-code")" == 0 ]] || die "$label debug-run failed"
    if [[ "$(cat "$previous/fatal-validator.exit-code")" == 0 &&
          "$(cat "$previous/validator.exit-code")" == 0 ]] &&
       rg -Fqx "$POSITIVE_RECEIPT_ZERO" "$previous/validator.txt" &&
       restore_receipt_ok "$previous" 0; then
        printf '%s\n' ZERO
        return 0
    fi
    if [[ "$(cat "$previous/fatal-validator.exit-code")" == 0 &&
          "$(cat "$previous/validator.exit-code")" == 0 ]] &&
       rg -Fqx "$POSITIVE_RECEIPT_FAIL" "$previous/validator.txt" &&
       restore_receipt_ok "$previous" 0; then
        printf '%s\n' FAIL
        return 0
    fi
    if [[ "$(cat "$previous/fatal-validator.exit-code")" == 0 &&
          "$(cat "$previous/validator.exit-code")" == 0 ]] &&
       rg -Fqx "$POSITIVE_RECEIPT_SFX" "$previous/validator.txt" &&
       restore_receipt_ok "$previous" 0; then
        printf '%s\n' SFX
        return 0
    fi
    die "$label candidate receipt mismatch"
}

require_same_class() {
    local want=$1 label=$2 got
    got=$(candidate_stage_class "$label")
    [[ "$got" == "$want" ]] || die "candidate classification mismatch: $label is $got, expected $want"
}

require_predecessors() {
    local class
    case "$MODE" in
        preflight) ;;
        commissioning) require_baseline_stage preflight ;;
        run-01) require_baseline_stage preflight; candidate_stage_class commissioning >/dev/null ;;
        run-02) require_baseline_stage preflight; class=$(candidate_stage_class commissioning); require_same_class "$class" run-01 ;;
        final-baseline) require_baseline_stage preflight; class=$(candidate_stage_class commissioning); require_same_class "$class" run-01; require_same_class "$class" run-02 ;;
        *) die "bad mode for predecessor check: $MODE" ;;
    esac
}

write_selftest_stage() {
    local dir=$1 label=$2 class=$3
    mkdir -p "$dir"
    sha256sum "${SELECTED_INPUTS[@]}" >"$dir/selected-inputs.sha256"
    printf 'mode=%s\nrp1=%s\nkernel=%s\nlinux=unchanged\ninitramfs=unchanged\nconfig_rp1=absent\nfeature=%s\n' "$label" "$([[ "$class" == baseline ]] && printf %s "$BASE_RP1" || printf %s "$CAND_RP1")" "$([[ "$class" == baseline ]] && printf %s "$BASE_KERNEL" || printf %s "$CAND_KERNEL")" "$FEATURE" >"$dir/selected-artifacts.txt"
    printf '0\n' >"$dir/debug-run.exit-code"
    if [[ "$class" == baseline ]]; then
        printf '0\n' >"$dir/fatal-validator.exit-code"
        printf '0\n' >"$dir/validator.exit-code"
        printf 'result=pass validation=baseline gpio25_events=96 rising=48 falling=48\n' >"$dir/validator.txt"
        printf 'result=pass rp1_final=%s kernel_final=%s linux_final=%s initramfs_final=%s config_final=%s config_rp1_final=absent exit=0\n' "$EXPECT_ORIG_RP1" "$EXPECT_ORIG_KERNEL" "$EXPECT_ORIG_LINUX" "$EXPECT_ORIG_INITRAMFS" "$EXPECT_CONFIG" >"$dir/tftp-restore.txt"
    elif [[ "$class" == ZERO ]]; then
        printf '0\n' >"$dir/fatal-validator.exit-code"
        printf '0\n' >"$dir/validator.exit-code"
        printf '%s\n' "$POSITIVE_RECEIPT_ZERO" >"$dir/validator.txt"
        printf 'result=pass rp1_final=%s kernel_final=%s linux_final=%s initramfs_final=%s config_final=%s config_rp1_final=absent exit=0\n' "$EXPECT_ORIG_RP1" "$EXPECT_ORIG_KERNEL" "$EXPECT_ORIG_LINUX" "$EXPECT_ORIG_INITRAMFS" "$EXPECT_CONFIG" >"$dir/tftp-restore.txt"
    elif [[ "$class" == FAIL ]]; then
        printf '0\n' >"$dir/fatal-validator.exit-code"
        printf '0\n' >"$dir/validator.exit-code"
        printf '%s\n' "$POSITIVE_RECEIPT_FAIL" >"$dir/validator.txt"
        printf 'result=pass rp1_final=%s kernel_final=%s linux_final=%s initramfs_final=%s config_final=%s config_rp1_final=absent exit=0\n' "$EXPECT_ORIG_RP1" "$EXPECT_ORIG_KERNEL" "$EXPECT_ORIG_LINUX" "$EXPECT_ORIG_INITRAMFS" "$EXPECT_CONFIG" >"$dir/tftp-restore.txt"
    elif [[ "$class" == SFX ]]; then
        printf '0\n' >"$dir/fatal-validator.exit-code"
        printf '0\n' >"$dir/validator.exit-code"
        printf '%s\n' "$POSITIVE_RECEIPT_SFX" >"$dir/validator.txt"
        printf 'result=pass rp1_final=%s kernel_final=%s linux_final=%s initramfs_final=%s config_final=%s config_rp1_final=absent exit=0\n' "$EXPECT_ORIG_RP1" "$EXPECT_ORIG_KERNEL" "$EXPECT_ORIG_LINUX" "$EXPECT_ORIG_INITRAMFS" "$EXPECT_CONFIG" >"$dir/tftp-restore.txt"
    else
        die "bad selftest class: $class"
    fi
}

self_test() {
    local tmp class
    require_static_inputs
    require_selected_inputs
    python3 -B -O "$BASELINE_VALIDATOR" --self-test >/dev/null
    python3 -B -O "$EXPERIMENT_VALIDATOR" --self-test >/dev/null
    printf 'selftest_selected_input_count=%s\n' "${#SELECTED_INPUTS[@]}"
    mkdir -p "$ART/static/tmp"
    tmp=$(mktemp -d --tmpdir="$ART/static/tmp" runner-selftest.XXXXXX)
    SELFTEST_TMP="$tmp"
    trap cleanup_selftest EXIT
    ART="$tmp/art"
    mkdir -p "$ART"/{preflight,commissioning,run-01,run-02,final-baseline}
    SELECTED_INPUTS=("$tmp/input")
    printf 'input\n' >"$tmp/input"
    python3 -B -O - "$EXPERIMENT_VALIDATOR" "$tmp/validator-run" <<'PY'
import importlib.util
import sys
from pathlib import Path

validator_path = Path(sys.argv[1])
run = Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("validator", validator_path)
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)
record = validator.load_record_validator()
validator.write_run(run, record.dump_words(record.fixture()), 401)
PY
    printf '%s  %s\n%s  %s\n' "$EXPECT_CAND_RP1" "$tmp/RP1.elf" "$EXPECT_CAND_KERNEL" "$tmp/kernel_2712.img" >"$tmp/validator-run/selected-inputs.sha256"
    python3 -B -O "$EXPERIMENT_VALIDATOR" run-01 "$tmp/validator-run" --expected-rp1-sha256 "$EXPECT_CAND_RP1" --expected-kernel-sha256 "$EXPECT_CAND_KERNEL" >/dev/null
    if python3 -B -O "$EXPERIMENT_VALIDATOR" run-01 "$tmp/validator-run" --expected-rp1-sha256 0000000000000000000000000000000000000000000000000000000000000000 --expected-kernel-sha256 "$EXPECT_CAND_KERNEL" >/dev/null 2>&1; then
        die "mismatched expected hash accepted"
    fi
    printf 'selftest_expected_hash_fixture=PASS\n'
    BASE_RP1="$tmp/base-RP1.elf"; BASE_KERNEL="$tmp/base-kernel.img"; CAND_RP1="$tmp/cand-RP1.elf"; CAND_KERNEL="$tmp/cand-kernel.img"
    write_selftest_stage "$ART/preflight" preflight baseline
    write_selftest_stage "$ART/commissioning" commissioning ZERO
    write_selftest_stage "$ART/run-01" run-01 ZERO
    write_selftest_stage "$ART/run-02" run-02 ZERO
    MODE=final-baseline; require_predecessors; printf 'selftest_ordered_pass=PASS\n'
    MODE=run-01; mv "$ART/preflight" "$ART/preflight.off"
    if ( require_predecessors ) 2>/dev/null; then die "missing preflight accepted"; fi
    mv "$ART/preflight.off" "$ART/preflight"; printf 'selftest_missing_preflight_rejected=PASS\n'
    mv "$ART/commissioning" "$ART/commissioning.off"
    if ( require_predecessors ) 2>/dev/null; then die "missing commissioning accepted"; fi
    mv "$ART/commissioning.off" "$ART/commissioning"; printf 'selftest_out_of_order_rejected=PASS\n'
    write_selftest_stage "$ART/run-01" run-01 FAIL
    MODE=run-02
    if ( require_predecessors ) 2>/dev/null; then die "mixed classes accepted"; fi
    printf 'selftest_mixed_class_rejected=PASS\n'
    write_selftest_stage "$ART/commissioning" commissioning ZERO
    write_selftest_stage "$ART/run-01" run-01 FAIL
    MODE=run-02
    if ( require_predecessors ) 2>/dev/null; then die "mixed STREX classes accepted"; fi
    printf 'selftest_mixed_strex_class_rejected=PASS\n'
    write_selftest_stage "$ART/commissioning" commissioning FAIL
    write_selftest_stage "$ART/run-01" run-01 FAIL
    class=$(candidate_stage_class commissioning); require_same_class "$class" run-01
    printf 'selftest_fail_cohort_allowed=PASS\n'
    write_selftest_stage "$ART/commissioning" commissioning SFX
    write_selftest_stage "$ART/run-01" run-01 SFX
    class=$(candidate_stage_class commissioning); require_same_class "$class" run-01
    printf 'selftest_sfx_cohort_allowed=PASS\n'
    MODE=preflight; RUN="$ART/preflight"
    if ( require_empty_stage_dir ) 2>/dev/null; then die "non-empty target accepted"; fi
    rm -f "$ART/preflight"/*
    require_empty_stage_dir
    [[ "${TFTP_NAMES[*]}" == 'RP1.elf kernel_2712.img linux_2712.img initramfs_2712 config.txt' ]]
    printf 'selftest_all_five_tftp_contract=PASS\nselftest_only_empty_target_allowed=PASS\n'
}

require_static_inputs() {
    [[ "$ROOT" == /* && -d "$ROOT" && ! -L "$ROOT" ]] || die "unsafe root: $ROOT"
    [[ "$ART" == "$ROOT"/artifacts/* && -d "$ART" && ! -L "$ART" ]] || die "unsafe artifact root: $ART"
    require_hash "$CAND_RP1" "$EXPECT_CAND_RP1" "candidate RP1"
    require_size "$CAND_RP1" "$EXPECT_CAND_RP1_SIZE" "candidate RP1"
    require_hash "$CAND_KERNEL" "$EXPECT_CAND_KERNEL" "candidate kernel"
    require_size "$CAND_KERNEL" "$EXPECT_CAND_KERNEL_SIZE" "candidate kernel"
    require_hash "$CAND_KERNEL_ELF" "$EXPECT_CAND_KERNEL_ELF" "candidate kernel ELF"
    require_size "$CAND_KERNEL_ELF" "$EXPECT_CAND_KERNEL_ELF_SIZE" "candidate kernel ELF"
    require_hash "$BASE_RP1" "$EXPECT_BASE_RP1" "baseline RP1"
    require_size "$BASE_RP1" "$EXPECT_BASE_RP1_SIZE" "baseline RP1"
    require_hash "$BASE_KERNEL" "$EXPECT_BASE_KERNEL" "baseline kernel"
    require_size "$BASE_KERNEL" "$EXPECT_BASE_KERNEL_SIZE" "baseline kernel"
}

require_protected_wip() {
    [[ "$(git -C /home/hotaru/RP1-hal-PoC branch --show-current)" == codex/feat-rp1-debug-stub ]] || die "RP1-hal-PoC branch changed"
    [[ "$(git -C /home/hotaru/RP1-hal-PoC rev-parse HEAD)" == 803da9c459f421fa6ce07b4f1ec93aa5788ae3d0 ]] || die "RP1-hal-PoC HEAD changed"
    [[ "$(git -C /home/hotaru/RP1-hal-PoC diff --binary | sha256sum | awk '{print $1}')" == 2ac5bb3b4d8e9aa2195bd1d4edd22a238a13114dd1b85270e32533ed5ade1f6e ]] || die "RP1-hal-PoC WIP diff changed"
    [[ "$(git -C /home/hotaru/RP1-hal-PoC diff --cached --binary | sha256sum | awk '{print $1}')" == e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]] || die "RP1-hal-PoC cached diff changed"
    [[ "$(git -C /home/hotaru/RP1-bootloader-PoC branch --show-current)" == codex/rp1-gdb-debug-stub ]] || die "RP1-bootloader-PoC branch changed"
    [[ "$(git -C /home/hotaru/RP1-bootloader-PoC rev-parse HEAD)" == f261589d07be1a762705bac7d485448f0ac37679 ]] || die "RP1-bootloader-PoC HEAD changed"
    [[ "$(git -C /home/hotaru/RP1-bootloader-PoC diff --binary | sha256sum | awk '{print $1}')" == 7bad69a4ba6dc71d10b0378e70f026474b6807758c6a0aa7f449cd08baa31510 ]] || die "RP1-bootloader-PoC WIP diff changed"
    [[ "$(git -C /home/hotaru/RP1-bootloader-PoC diff --cached --binary | sha256sum | awk '{print $1}')" == e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 ]] || die "RP1-bootloader-PoC cached diff changed"
}

dry_run() {
    local report stamp static_report dump_report
    MODE="${1:-}"; RUN="$ART/$MODE"
    case "$MODE" in preflight|commissioning|run-01|run-02|final-baseline) ;; *) die "usage: $0 --dry-run MODE" ;; esac
    require_static_inputs
    require_protected_wip
    require_selected_inputs
    require_empty_stage_dir
    if [[ "$MODE" != preflight ]]; then require_predecessors; fi
    mkdir -p "$ART/reports"
    stamp=$(date +%Y%m%d-%H%M%S)
    static_report="$ART/reports/dry-run-static-$MODE-$stamp.txt"
    dump_report="$ART/reports/dry-run-dump160-static-$MODE-$stamp.txt"
    (cd "$SOURCE_REPO" && TMPDIR="$ART/static/tmp" "$STATIC_VALIDATOR" "$CAND_RP1") >"$static_report" 2>&1
    (cd "$SOURCE_REPO" && TMPDIR="$ART/static/tmp" "$STATIC_VALIDATOR" --selftest) >>"$static_report" 2>&1
    TMPDIR="$ART/static/tmp" python3 -B -O "$DUMP_STATIC_VALIDATOR" --repo "$DUMP_SOURCE_REPO" --elf "$CAND_KERNEL_ELF" >"$dump_report" 2>&1
    TMPDIR="$ART/static/tmp" python3 -B -O "$DUMP_STATIC_VALIDATOR" --repo "$DUMP_SOURCE_REPO" --elf "$CAND_KERNEL_ELF" --selftest >>"$dump_report" 2>&1
    report="$ART/reports/dry-run-$MODE-$stamp.txt"
    {
        printf 'result=pass dry-run=%s\nstage_dir_empty=true\nselected_inputs_lines=%s\nstatic_validator=%s\ndump160_static_validator=%s\n' "$MODE" "${#SELECTED_INPUTS[@]}" "$static_report" "$dump_report"
        sha256sum "${SELECTED_INPUTS[@]}"
    } >"$report"
    printf 'report=%s\nresult=pass dry-run=%s\n' "$report" "$MODE"
}

atomic_copy() {
    local src=$1 dst=$2 tmp
    tmp=$(mktemp --tmpdir="$TFTP" ".$(basename "$dst").exa1.XXXXXX")
    if ! cp -a -- "$src" "$tmp" || ! mv -f -- "$tmp" "$dst"; then
        rm -f -- "$tmp"; return 1
    fi
}

stop_debug_run() {
    [[ -n "$debug_pid" ]] || return 0
    kill -TERM -- "-$debug_pid" 2>/dev/null || kill -TERM "$debug_pid" 2>/dev/null || true
    wait "$debug_pid" 2>/dev/null || true
    debug_pid=
}

release_controls() {
    "$CM5CTL" nrpiboot-off >/dev/null 2>&1 || true
    "$CM5CTL" pwr-release >/dev/null 2>&1 || true
    "$CM5CTL" debug-disarm >/dev/null 2>&1 || true
    "$CM5CTL" wiring-disarm >/dev/null 2>&1 || true
}

process_gate() {
    local suffix=$1 holders_rc processes_rc
    set +e
    lsof -w "$ESP32" "$UART0" "$UART10" >"$RUN/serial-holders-$suffix.txt" 2>&1
    holders_rc=$?
    pgrep -af '[c]apture-uart|cm5ctl.py [d]ebug-run|[p]icocom|[m]inicom|[s]ocat' >"$RUN/processes-$suffix.txt" 2>&1
    processes_rc=$?
    set -e
    [[ "$holders_rc" -eq 1 && "$processes_rc" -eq 1 ]]
}

restore_and_release() {
    local rc=$? copy_rc=0 sync_rc rp1_final kernel_final linux_final initramfs_final config_final result=pass name
    trap - EXIT INT TERM
    set +e
    stop_debug_run
    release_controls
    for name in "${TFTP_NAMES[@]}"; do atomic_copy "$RUN/tftp-before/$name" "$TFTP/$name" || copy_rc=1; done
    rm -f -- "$TFTP/config_rp1.txt"
    sync; sync_rc=$?
    sha256sum "$TFTP/RP1.elf" "$TFTP/kernel_2712.img" "$TFTP/linux_2712.img" "$TFTP/initramfs_2712" "$TFTP/config.txt" >"$RUN/tftp-final.sha256" 2>&1
    rp1_final=$(sha_value "$TFTP/RP1.elf"); kernel_final=$(sha_value "$TFTP/kernel_2712.img"); linux_final=$(sha_value "$TFTP/linux_2712.img"); initramfs_final=$(sha_value "$TFTP/initramfs_2712"); config_final=$(sha_value "$TFTP/config.txt")
    for name in "${TFTP_NAMES[@]}"; do cmp -s "$RUN/tftp-before/$name" "$TFTP/$name" || copy_rc=1; done
    if [[ "$copy_rc" -ne 0 || "$sync_rc" -ne 0 || "$rp1_final" != "$EXPECT_ORIG_RP1" || "$kernel_final" != "$EXPECT_ORIG_KERNEL" || "$linux_final" != "$EXPECT_ORIG_LINUX" || "$initramfs_final" != "$EXPECT_ORIG_INITRAMFS" || "$config_final" != "$EXPECT_CONFIG" || -e "$TFTP/config_rp1.txt" || -L "$TFTP/config_rp1.txt" ]]; then
        result=fail; rc=90
    fi
    "$CM5CTL" status >"$RUN/esp32-status-final.txt" 2>&1
    rg -q '^nrpiboot=release pwr_boot=release trace=disarmed pwm_capture=disarmed$' "$RUN/esp32-status-final.txt" || { result=fail; rc=91; }
    "$CM5CTL" wiring-status >"$RUN/wiring-status-final.txt" 2>&1
    "$CM5CTL" i2c-stats >"$RUN/i2c-stats-final.txt" 2>&1
    rg -q '^wiring=disarmed miso=hi-z ' "$RUN/wiring-status-final.txt" || { result=fail; rc=91; }
    rg -q '^i2c_addr=0x2d rx=0 bytes=0 short=0 bad_magic=0 overflow=0 ' "$RUN/i2c-stats-final.txt" && rg -qx 'OK' "$RUN/i2c-stats-final.txt" || { result=fail; rc=91; }
    process_gate final || { result=fail; rc=92; }
    printf 'result=%s rp1_final=%s kernel_final=%s linux_final=%s initramfs_final=%s config_final=%s config_rp1_final=absent exit=%s\n' "$result" "$rp1_final" "$kernel_final" "$linux_final" "$initramfs_final" "$config_final" "$rc" >"$RUN/tftp-restore.txt"
    exit "$rc"
}

case "$MODE" in
    --self-test) self_test; exit 0 ;;
    --dry-run) dry_run "${2:-}"; exit 0 ;;
    preflight|commissioning|run-01|run-02|final-baseline) ;;
    *) die "usage: $0 preflight|commissioning|run-01|run-02|final-baseline|--dry-run MODE|--self-test" ;;
esac

require_static_inputs
require_protected_wip
[[ -d "$TFTP" && ! -L "$TFTP" ]] || die "unsafe TFTP root: $TFTP"
require_empty_stage_dir
require_selected_inputs
[[ -x "$CM5CTL" ]] || die "cm5ctl is not executable"
[[ -x "$CAPTURE_UART" ]] || die "capture-uart is not executable"
command -v "$SYSTEMCTL" >/dev/null || die "systemctl command missing"
command -v timeout >/dev/null || die "timeout command missing"
for dev in "$ESP32" "$UART0" "$UART10"; do [[ -e "$dev" ]] || die "missing device: $dev"; done
[[ ! -e "$TFTP/config_rp1.txt" && ! -L "$TFTP/config_rp1.txt" ]] || die "config_rp1.txt must be absent"
[[ "$(sha_value "$TFTP/RP1.elf")" == "$EXPECT_ORIG_RP1" ]] || die "unexpected stock RP1.elf"
[[ "$(sha_value "$TFTP/kernel_2712.img")" == "$EXPECT_ORIG_KERNEL" ]] || die "unexpected stock kernel_2712.img"
[[ "$(sha_value "$TFTP/linux_2712.img")" == "$EXPECT_ORIG_LINUX" ]] || die "unexpected linux_2712.img"
[[ "$(sha_value "$TFTP/initramfs_2712")" == "$EXPECT_ORIG_INITRAMFS" ]] || die "unexpected initramfs_2712"
[[ "$(sha_value "$TFTP/config.txt")" == "$EXPECT_CONFIG" ]] || die "unexpected config.txt"

mkdir -p "$ROOT/locks"
exec 9>"$ROOT/locks/rp1-hardware-tftp.lock"
flock -n 9 || die "another hardware/TFTP run holds the lock"
require_predecessors
mkdir -p "$RUN/debug-run" "$RUN/tftp-before" "$ART/static/tmp"
(cd "$SOURCE_REPO" && TMPDIR="$ART/static/tmp" "$STATIC_VALIDATOR" "$CAND_RP1") >"$RUN/static-validator.txt" 2>&1 || die "static validator failed"
(cd "$SOURCE_REPO" && TMPDIR="$ART/static/tmp" "$STATIC_VALIDATOR" --selftest) >>"$RUN/static-validator.txt" 2>&1 || die "static validator selftest failed"
TMPDIR="$ART/static/tmp" python3 -B -O "$DUMP_STATIC_VALIDATOR" --repo "$DUMP_SOURCE_REPO" --elf "$CAND_KERNEL_ELF" >"$RUN/dump160-static-validator.txt" 2>&1 || die "dump160 static validator failed"
TMPDIR="$ART/static/tmp" python3 -B -O "$DUMP_STATIC_VALIDATOR" --repo "$DUMP_SOURCE_REPO" --elf "$CAND_KERNEL_ELF" --selftest >>"$RUN/dump160-static-validator.txt" 2>&1 || die "dump160 static validator selftest failed"
for name in "${TFTP_NAMES[@]}"; do cp -a -- "$TFTP/$name" "$RUN/tftp-before/$name"; done
printf 'absent\n' >"$RUN/tftp-before/config_rp1.state"
sha256sum "$TFTP/RP1.elf" "$TFTP/kernel_2712.img" "$TFTP/linux_2712.img" "$TFTP/initramfs_2712" "$TFTP/config.txt" >"$RUN/tftp-before.sha256"
for name in "${TFTP_NAMES[@]}"; do cmp -s "$TFTP/$name" "$RUN/tftp-before/$name" || die "$name backup mismatch"; done
trap restore_and_release EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sha256sum "${SELECTED_INPUTS[@]}" >"$RUN/selected-inputs.sha256"
[[ "$(sha_value "$NETBOOT_CONF")" == "$EXPECT_ACTIVE_ROOT_CONF_SHA" ]] || die "netboot conf authority mismatch"
process_gate before || die "serial holder or conflicting process exists"
"$CM5CTL" status >"$RUN/esp32-status-before.txt" 2>&1
rg -q '^nrpiboot=release pwr_boot=release trace=disarmed pwm_capture=disarmed$' "$RUN/esp32-status-before.txt" || die "ESP32 unsafe state"
"$CM5CTL" debug-disarm >"$RUN/debug-disarm-before.txt" 2>&1
"$CM5CTL" wiring-disarm >"$RUN/wiring-disarm-before.txt" 2>&1
"$CM5CTL" wiring-status >"$RUN/wiring-status-before.txt" 2>&1
rg -q '^wiring=disarmed miso=hi-z ' "$RUN/wiring-status-before.txt" || die "ESP32 wiring unsafe"
"$CM5CTL" i2c-stats >"$RUN/i2c-stats-before.txt" 2>&1
rg -q '^i2c_addr=0x2d rx=0 bytes=0 short=0 bad_magic=0 overflow=0 ' "$RUN/i2c-stats-before.txt" || die "I2C stats not zero before run"
"$SYSTEMCTL" is-active --quiet "$NETBOOT_SERVICE" || die "netboot service inactive"
"$SYSTEMCTL" show "$NETBOOT_SERVICE" -p ActiveState -p SubState -p ExecStart --no-pager >"$RUN/netboot-service-authority.txt"
rg -q '^ActiveState=active$' "$RUN/netboot-service-authority.txt" || die "netboot service not active"
rg -q '^SubState=running$' "$RUN/netboot-service-authority.txt" || die "netboot service not running"
rg -Fq -- "--conf-file=$NETBOOT_CONF" "$RUN/netboot-service-authority.txt" || die "netboot conf not pinned"
[[ "$(rg -Fxc "tftp-root=$TFTP" "$NETBOOT_CONF")" == 1 ]] || die "TFTP root mismatch"

case "$MODE" in
    preflight|final-baseline) SELECT_RP1="$BASE_RP1"; SELECT_KERNEL="$BASE_KERNEL"; SELECT_EXPECT_RP1="$EXPECT_BASE_RP1"; SELECT_EXPECT_KERNEL="$EXPECT_BASE_KERNEL"; DURATION=150 ;;
    *) SELECT_RP1="$CAND_RP1"; SELECT_KERNEL="$CAND_KERNEL"; SELECT_EXPECT_RP1="$EXPECT_CAND_RP1"; SELECT_EXPECT_KERNEL="$EXPECT_CAND_KERNEL"; DURATION=60 ;;
esac
DEBUG_TIMEOUT="${CM5_EXA1_DEBUG_TIMEOUT:-$((DURATION + 30))}"
[[ "$DEBUG_TIMEOUT" =~ ^[1-9][0-9]*$ && "$DEBUG_TIMEOUT" -le 600 ]] || die "invalid external debug timeout"
{
        printf '%s\n' 'Exclusive shared SRAM canonical LDREX-STR-STREX candidate timeout is enforced by host coreutils timeout and ESP32 debug-run duration.'
    printf '%s\n' 'On timeout or validation failure, restore exact captured stock five-file TFTP set and release/disarm controls.'
    printf '%s\n' 'Do not use direct MMIO, GDB, unknown reset/clock/POWER/PCIe/iATU, or BAR fallback.'
} >"$RUN/recovery-contract.txt"
printf 'mode=%s\nrp1=%s\nkernel=%s\nlinux=unchanged\ninitramfs=unchanged\nconfig_rp1=absent\nfeature=%s\n' "$MODE" "$SELECT_RP1" "$SELECT_KERNEL" "$FEATURE" >"$RUN/selected-artifacts.txt"
atomic_copy "$SELECT_RP1" "$TFTP/RP1.elf"
atomic_copy "$SELECT_KERNEL" "$TFTP/kernel_2712.img"
sync
sha256sum "$TFTP/RP1.elf" "$TFTP/kernel_2712.img" "$TFTP/linux_2712.img" "$TFTP/initramfs_2712" "$TFTP/config.txt" >"$RUN/tftp-deployed.sha256"
[[ "$(sha_value "$TFTP/RP1.elf")" == "$SELECT_EXPECT_RP1" ]]
[[ "$(sha_value "$TFTP/kernel_2712.img")" == "$SELECT_EXPECT_KERNEL" ]]
[[ "$(sha_value "$TFTP/linux_2712.img")" == "$EXPECT_ORIG_LINUX" ]]
[[ "$(sha_value "$TFTP/initramfs_2712")" == "$EXPECT_ORIG_INITRAMFS" ]]
[[ "$(sha_value "$TFTP/config.txt")" == "$EXPECT_CONFIG" ]]
[[ ! -e "$TFTP/config_rp1.txt" && ! -L "$TFTP/config_rp1.txt" ]]

debug_command=(setsid timeout --signal=TERM --kill-after=10s "${DEBUG_TIMEOUT}s" "$CM5CTL" debug-run --trigger force-boot --duration "$DURATION" --uart-mode capture --uart0 "$UART0" --uart10 "$UART10" --out-dir "$RUN/debug-run")
printf '%q ' "${debug_command[@]}" >"$RUN/debug-run-command.txt"; printf '\n' >>"$RUN/debug-run-command.txt"
date --iso-8601=seconds >"$RUN/run-start.txt"
set +e
"${debug_command[@]}" >"$RUN/debug-run.stdout" 2>"$RUN/debug-run.stderr" &
debug_pid=$!
wait "$debug_pid"
debug_rc=$?
debug_pid=
set -e
printf '%s\n' "$debug_rc" >"$RUN/debug-run.exit-code"

capture_result="$RUN/debug-run/uart/capture-uart.out"
require_file "$capture_result"
uart_dir=$(tail -n 1 "$capture_result")
case "$uart_dir" in "$ROOT"/logs/*-uart) ;; *) die "unexpected UART capture path: $uart_dir" ;; esac
for uart in uart0 uart10; do require_file "$uart_dir/$uart.log"; cp -a -- "$uart_dir/$uart.log" "$RUN/$uart.log"; done
for evidence in metadata.txt esp32-status-after.txt esp32-trace.json; do require_file "$RUN/debug-run/$evidence"; done
"$CM5CTL" i2c-stats >"$RUN/i2c-stats-after.txt" 2>&1
"$CM5CTL" wiring-status >"$RUN/wiring-status-after.txt" 2>&1
rg -q '^wiring=disarmed miso=hi-z ' "$RUN/wiring-status-after.txt" || die "ESP32 wiring not restored"
rg -q '^i2c_addr=0x2d rx=0 bytes=0 short=0 bad_magic=0 overflow=0 ' "$RUN/i2c-stats-after.txt" || die "I2C stats changed during run"
date --iso-8601=seconds >"$RUN/run-end.txt"

set +e
python3 -B -O "$COMMON_VALIDATOR" --fatal-only "$RUN/uart10.log" >"$RUN/fatal-validator.txt" 2>&1
fatal_validator_rc=$?
set -e
printf '%s\n' "$fatal_validator_rc" >"$RUN/fatal-validator.exit-code"
[[ "$fatal_validator_rc" -eq 0 || "$fatal_validator_rc" -eq 2 ]] || exit 81

set +e
case "$MODE" in
    preflight|final-baseline) python3 -B -O "$BASELINE_VALIDATOR" --baseline "$RUN/uart10.log" "$RUN/debug-run/esp32-status-after.txt" "$RUN/debug-run/esp32-trace.json" >"$RUN/validator.txt" 2>&1 ;;
    *) python3 -B -O "$EXPERIMENT_VALIDATOR" "$MODE" "$RUN" --expected-rp1-sha256 "$EXPECT_CAND_RP1" --expected-kernel-sha256 "$EXPECT_CAND_KERNEL" >"$RUN/validator.txt" 2>&1 ;;
esac
validator_rc=$?
set -e
printf '%s\n' "$validator_rc" >"$RUN/validator.exit-code"
[[ "$debug_rc" -eq 0 ]] || exit "$debug_rc"
    [[ "$validator_rc" -eq 0 || "$validator_rc" -eq 81 ]] || exit 81
case "$MODE" in
    preflight|final-baseline) rg -q '^result=pass validation=baseline\b' "$RUN/validator.txt" || exit 81 ;;
    commissioning|run-01|run-02)
        rg -Fqx "$POSITIVE_RECEIPT_ZERO" "$RUN/validator.txt" ||
            rg -Fqx "$POSITIVE_RECEIPT_FAIL" "$RUN/validator.txt" ||
            rg -Fqx "$POSITIVE_RECEIPT_SFX" "$RUN/validator.txt" || exit 81
        ;;
esac
