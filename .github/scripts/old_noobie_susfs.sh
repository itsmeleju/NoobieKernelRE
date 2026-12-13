#!/usr/bin/env bash
# ==============================================================================
# Script Info : Noobie-SUSFS_Script by NoobieThingZ
# Version     : v1.2
# Build Date  : 2026-12-09
# Target      : Non-GKI 4.14 Kernel (Samsung Galaxy A32 4G) - SUSFS v2.4.0
# ==============================================================================

set -o pipefail

# ------------------------------------------------------------------------------
# User-Configurable Variables (Defaults kept empty as requested)
# ------------------------------------------------------------------------------
SCRIPT_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR=""      # Auto-detected if empty
DEFCONFIG_PATH="arch/arm64/configs"
DEFCONFIG_NAME="Noobie_SUSFS_defconfig"  # Example: "Noobie_SUSFS_defconfig" (Default: empty)
PATCHES="susfs_patch_to_4.14.patch"          # Example: "susfs_patch_to_4.14.patch" (Default: empty)
SCRIPT_SH=""        # Example: "susfs_inline_hook_patches.sh" (Default: empty)

# ------------------------------------------------------------------------------
# Colors & Formatting
# ------------------------------------------------------------------------------
RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
CYAN='\033[1;36m'
BOLD='\033[1m'
RESET='\033[0m'

BACKUP_DIR=""
CHANGES_APPLIED=0

banner() {
    clear 2>/dev/null || true
    echo -e "${CYAN}======================================================================${RESET}"
    echo -e "${BOLD}  Noobie-SUSFS_Script by NoobieThingZ  |  v1.3 |  Build: 2026-12-09  ${RESET}"
    echo -e "${CYAN}======================================================================${RESET}"
    echo ""
}

info()    { echo -e "${BLUE}[INFO]${RESET} $1"; }
ok()      { echo -e "${GREEN}[PASS]${RESET} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET} $1"; }
err()     { echo -e "${RED}[ERROR]${RESET} $1"; }
step()    { echo -e "\n${CYAN}>>> STEP $1${RESET}"; }

sanitize_input() {
    # Remove Windows CR (\r), surrounding quotes, and leading/trailing spaces
    echo "$1" | tr -d '\r' | sed -e 's/^[[:space:]"'\'']*//' -e 's/[[:space:]"'\'']*$//'
}

abort_script() {
    local reason="$1"
    echo ""
    echo -e "${RED}======================================================================${RESET}"
    echo -e "${RED}[ABORTED] Script halted due to failure!${RESET}"
    echo -e "${RED}[REASON ] ${reason}${RESET}"
    echo -e "${RED}======================================================================${RESET}"
    exit 1
}

rollback_changes() {
    local reason="$1"
    warn "Initiating automatic rollback due to: ${reason}"
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        git checkout -- . >/dev/null 2>&1
        git clean -fd >/dev/null 2>&1
    fi
    if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
        cp -a "${BACKUP_DIR}/." . 2>/dev/null || true
        rm -rf "$BACKUP_DIR"
    fi
    abort_script "Rolled back all changes cleanly. Cause: ${reason}"
}

ask_confirm() {
    local prompt_msg="$1"
    local reply
    echo -ne "${YELLOW}[USER INPUT]${RESET} ${prompt_msg} [Y/n]: "
    read -r reply
    reply=$(sanitize_input "${reply:-Y}")
    case "$reply" in
        [Yy]|[Yy][Ee][Ss]) return 0 ;;
        *) return 1 ;;
    esac
}

detect_scripts_dir() {
    if [[ -n "$SCRIPTS_DIR" && -d "$SCRIPTS_DIR" ]]; then
        SCRIPTS_DIR="$(cd "$SCRIPTS_DIR" && pwd)"
        return 0
    fi

    local candidates=(
        "./scripts_patches"
        "./NoobieKernelRE/scripts_patches"
        "../scripts_patches"
        "../NoobieKernelRE/scripts_patches"
        "../../scripts_patches"
        "../../NoobieKernelRE/scripts_patches"
        "$HOME/NoobieKernelRE/scripts_patches"
        "$SCRIPT_SELF_DIR"
    )
    for dir in "${candidates[@]}"; do
        if [[ -d "$dir" ]]; then
            SCRIPTS_DIR="$(cd "$dir" && pwd)"
            return 0
        fi
    done

    # Fallback search up to 3 levels from parent directory
    local found_dir
    found_dir=$(find .. -maxdepth 3 -type d -name "scripts_patches" 2>/dev/null | head -n 1)
    if [[ -n "$found_dir" && -d "$found_dir" ]]; then
        SCRIPTS_DIR="$(cd "$found_dir" && pwd)"
        return 0
    fi
}

check_kernel_root() {
    if [[ ! -f "Makefile" || ! -d "fs" || ! -d "kernel" || ! -d "drivers" ]]; then
        abort_script "Not in a Linux kernel root directory (current pwd: $(pwd))."
    fi
    detect_scripts_dir
}

# ==============================================================================
# STEP A: Check KernelSU Directories, Symlink, Repo URL, Branch & Variant
# ==============================================================================
step_a_check_ksu() {
    step "[A] Checking KernelSU Directory, Symlink & Source Metadata"

    if [[ ! -d "KernelSU" ]]; then
        err "Missing 'KernelSU/' directory in kernel root ($(pwd))."
        abort_script "KernelSU/ directory not found. Clone your KSU source into ./KernelSU first."
    fi

    if [[ ! -d "KernelSU/kernel" ]]; then
        err "'KernelSU/kernel' subdirectory is missing."
        abort_script "Invalid KernelSU layout: KernelSU/kernel/ does not exist."
    fi

    if [[ ! -L "drivers/kernelsu" ]]; then
        if [[ -e "drivers/kernelsu" ]]; then
            err "'drivers/kernelsu' exists, but it is NOT a symlink."
            abort_script "drivers/kernelsu must be a symlink pointing to ../KernelSU/kernel (found regular file/dir)."
        else
            err "Symlink 'drivers/kernelsu' is missing."
            abort_script "drivers/kernelsu symlink does not exist. Expected: ln -sf ../KernelSU/kernel drivers/kernelsu"
        fi
    fi

    local link_target resolved_link resolved_expected
    link_target=$(readlink "drivers/kernelsu")
    resolved_link=$(readlink -f "drivers/kernelsu" 2>/dev/null || true)
    resolved_expected=$(readlink -f "KernelSU/kernel" 2>/dev/null || true)

    if [[ -z "$resolved_link" || "$resolved_link" != "$resolved_expected" ]]; then
        err "Broken or mispointed symlink at 'drivers/kernelsu' -> '${link_target}'"
        abort_script "drivers/kernelsu resolves to '${resolved_link:-INVALID}', expected '${resolved_expected}'."
    fi

    ok "KernelSU/ directory found and drivers/kernelsu -> ${link_target} is valid."

    local ksu_url="Unknown (Not a git repo / detached)"
    local ksu_branch="Unknown"
    local ksu_commit="Unknown"

    if git -C KernelSU rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        ksu_url=$(git -C KernelSU remote get-url origin 2>/dev/null || echo "No remote 'origin'")
        ksu_branch=$(git -C KernelSU symbolic-ref --short HEAD 2>/dev/null || git -C KernelSU describe --tags --exact-match 2>/dev/null || echo "Detached HEAD")
        ksu_commit=$(git -C KernelSU rev-parse --short HEAD 2>/dev/null || echo "Unknown")
    fi

    local ksu_variant="Official KernelSU / Generic KSU"
    local detect_blob="${ksu_url} $(cat KernelSU/kernel/Kconfig KernelSU/kernel/Makefile 2>/dev/null)"
    if echo "$detect_blob" | grep -qi "BakaSU"; then
        ksu_variant="BakaSU"
    elif echo "$detect_blob" | grep -qi "SukiSU"; then
        ksu_variant="SukiSU / SukiSU-Ultra"
    elif echo "$detect_blob" | grep -qiE "KsuXX|XXKSU|xxksu"; then
        ksu_variant="KsuXX (XXKSU)"
    elif echo "$detect_blob" | grep -qi "KernelSU-Next"; then
        ksu_variant="KernelSU-Next"
    elif echo "$detect_blob" | grep -qi "RKSU"; then
        ksu_variant="RKSU"
    elif echo "$detect_blob" | grep -qi "MKSU"; then
        ksu_variant="MKSU"
    fi

    echo -e "  ${BOLD}Detected KSU Variant :${RESET} ${GREEN}${ksu_variant}${RESET}"
    echo -e "  ${BOLD}Source Repo URL      :${RESET} ${ksu_url}"
    echo -e "  ${BOLD}Branch / Tag         :${RESET} ${ksu_branch} (${ksu_commit})"
    echo -e "  ${BOLD}Symlink Location     :${RESET} drivers/kernelsu -> ${link_target}"

    if ! ask_confirm "Confirm this KernelSU source and layout are correct?"; then
        abort_script "User rejected KernelSU source/layout verification in Step [A]."
    fi
    ok "Step [A] verified and confirmed by user."
}

# ==============================================================================
# STEP B & C: Scan for Incompatible Manual Hooks & Report File + Line Numbers
# ==============================================================================
step_bc_check_manual_hooks() {
    step "[B & C] Scanning for Outdated/Incompatible Manual KSU Hooks"

    local target_files=(
        "fs/stat.c"
        "fs/exec.c"
        "fs/open.c"
        "fs/read_write.c"
        "kernel/reboot.c"
        "kernel/sys.c"
        "drivers/input/input.c"
    )

    local hook_regex='CONFIG_KSU_MANUAL_HOOK|CONFIG_KSU_WITH_KPROBES|ksu_handle_execveat|ksu_handle_stat|ksu_handle_vfs_read|ksu_handle_input_handle_event|ksu_handle_sys_reboot|ksu_handle_setuid|#if(def)?[[:space:]]+(defined\()?CONFIG_KSU(\))?([[:space:]]|$)'

    local found_issues=0
    local report_output=""

    for f in "${target_files[@]}"; do
        if [[ -f "$f" ]]; then
            local matches
            matches=$(grep -nE "$hook_regex" "$f" 2>/dev/null || true)
            if [[ -n "$matches" ]]; then
                found_issues=1
                report_output+="\n${RED}  File: ${f}${RESET}\n"
                while IFS= read -r line; do
                    report_output+="    Line ${line}\n"
                done <<< "$matches"
            fi
        else
            warn "Expected kernel file '${f}' not found (skipping individual check)."
        fi
    done

    local extra_matches
    extra_matches=$(grep -rnE --exclude-dir="kernelsu" \
        'CONFIG_KSU_MANUAL_HOOK|ksu_handle_execveat|ksu_handle_stat|ksu_handle_vfs_read|ksu_handle_input_handle_event|ksu_handle_sys_reboot' \
        fs/ drivers/ 2>/dev/null || true)

    if [[ -n "$extra_matches" ]]; then
        found_issues=1
        report_output+="\n${RED}  Additional hits in fs/ or drivers/:${RESET}\n"
        while IFS= read -r line; do
            report_output+="    ${line}\n"
        done <<< "$extra_matches"
    fi

    if [[ $found_issues -ne 0 ]]; then
        err "Incompatible/manual KSU hooks detected! These MUST be removed before applying SUSFS:"
        echo -e "$report_output"
        abort_script "Step [B/C] failed: Clean up the listed CONFIG_KSU_MANUAL_HOOK / legacy CONFIG_KSU hooks first."
    fi

    ok "Step [B & C] passed: No conflicting manual KSU hooks found in core kernel files."
}

# ==============================================================================
# STEP D: Defconfig Check & drivers/Kconfig + drivers/Makefile Auto-Wiring
# ==============================================================================
step_d_check_configs() {
    step "[D] Checking Defconfig & drivers/{Kconfig,Makefile} Integration"

    DEFCONFIG_NAME=$(sanitize_input "$DEFCONFIG_NAME")
    if [[ -z "$DEFCONFIG_NAME" ]]; then
        echo -ne "${YELLOW}[USER INPUT]${RESET} DEFCONFIG_NAME is empty. Enter defconfig name under '${DEFCONFIG_PATH}/' (e.g., Noobie_SUSFS_defconfig) or press Enter to skip: "
        read -r DEFCONFIG_NAME
        DEFCONFIG_NAME=$(sanitize_input "$DEFCONFIG_NAME")
    fi

    if [[ -n "$DEFCONFIG_NAME" ]]; then
        local full_defconfig="${DEFCONFIG_PATH}/${DEFCONFIG_NAME}"
        if [[ ! -f "$full_defconfig" ]]; then
            err "Defconfig not found at '${full_defconfig}'."
            abort_script "Invalid DEFCONFIG_NAME: '${full_defconfig}' does not exist."
        fi

        info "Inspecting ${full_defconfig} for unwanted/deprecated hooks..."
        local bad_configs_regex='^(CONFIG_KSU_MANUAL_HOOK|CONFIG_KSU_WITH_KPROBES|CONFIG_KSU_SUSFS_SUS_SU|CONFIG_KSU_SUSFS_ADD_SUS_MOUNT|CONFIG_KSU_SUSFS_ADD_TRY_UMOUNT|CONFIG_KSU_SUSFS_SHOW_SUS_SU_WORKING_MODE|CONFIG_KSU_SUSFS_IS_SUS_SU_READY)=y'
        local bad_hits
        bad_hits=$(grep -nE "$bad_configs_regex" "$full_defconfig" 2>/dev/null || true)

        if [[ -n "$bad_hits" ]]; then
            err "Unwanted, incompatible, or deprecated SUSFS v2.4.0 options found in ${full_defconfig}:"
            while IFS= read -r line; do
                echo -e "  ${RED}Line ${line}${RESET}"
            done <<< "$bad_hits"
            abort_script "Step [D] failed: Remove incompatible/deprecated options from ${full_defconfig}."
        fi

        if ! grep -q "^CONFIG_KSU=y" "$full_defconfig"; then
            warn "'CONFIG_KSU=y' is not currently enabled in ${full_defconfig}."
        fi
        if ! grep -q "^CONFIG_KSU_SUSFS=y" "$full_defconfig"; then
            warn "'CONFIG_KSU_SUSFS=y' is not currently enabled in ${full_defconfig} (remember to enable it before building)."
        fi
        ok "Defconfig '${full_defconfig}' contains no incompatible/deprecated hooks."
    else
        warn "DEFCONFIG_NAME skipped (left empty)."
    fi

    local kconfig_line='source "drivers/kernelsu/Kconfig"'
    if grep -Fq "$kconfig_line" "drivers/Kconfig"; then
        ok "drivers/Kconfig already includes '${kconfig_line}' (skipping)."
    else
        err "Missing '${kconfig_line}' in drivers/Kconfig!"
        info "Auto-applying '${kconfig_line}' to drivers/Kconfig..."
        if grep -q "^endmenu" "drivers/Kconfig"; then
            sed -i '/^endmenu/i source "drivers/kernelsu/Kconfig"' "drivers/Kconfig"
        else
            echo "$kconfig_line" >> "drivers/Kconfig"
        fi
        if grep -Fq "$kconfig_line" "drivers/Kconfig"; then
            ok "Successfully added '${kconfig_line}' to drivers/Kconfig."
        else
            abort_script "Failed to auto-apply Kconfig entry to drivers/Kconfig."
        fi
    fi

    local makefile_line='obj-$(CONFIG_KSU) += kernelsu/'
    if grep -Fq "$makefile_line" "drivers/Makefile"; then
        ok "drivers/Makefile already includes '${makefile_line}' (skipping)."
    else
        err "Missing '${makefile_line}' in drivers/Makefile!"
        info "Auto-applying '${makefile_line}' to drivers/Makefile..."
        echo "$makefile_line" >> "drivers/Makefile"
        if grep -Fq "$makefile_line" "drivers/Makefile"; then
            ok "Successfully added '${makefile_line}' to drivers/Makefile."
        else
            abort_script "Failed to auto-apply Makefile entry to drivers/Makefile."
        fi
    fi

    ok "Step [D] passed."
}

# ==============================================================================
# STEP E: Safe-Run Dry-Check, chmod +x & Snapshot Backup
# ==============================================================================
resolve_asset_path() {
    local raw_item="$1"
    local item
    item=$(sanitize_input "$raw_item")
    item="${item/#\~/$HOME}"

    local base_name
    base_name="$(basename "$item")"

    local search_paths=(
        "$item"
        "./${item}"
        "${SCRIPTS_DIR}/${item}"
        "${SCRIPTS_DIR}/${base_name}"
        "./scripts_patches/${base_name}"
        "./NoobieKernelRE/scripts_patches/${base_name}"
        "../scripts_patches/${base_name}"
        "../NoobieKernelRE/scripts_patches/${base_name}"
        "../../scripts_patches/${base_name}"
        "../../NoobieKernelRE/scripts_patches/${base_name}"
        "${SCRIPT_SELF_DIR}/${base_name}"
    )

    for candidate in "${search_paths[@]}"; do
        if [[ -n "$candidate" && -f "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done

    # Deep fallback search
    local deep_hit
    deep_hit=$(find . .. -maxdepth 4 -type f -name "$base_name" 2>/dev/null | head -n 1)
    if [[ -n "$deep_hit" && -f "$deep_hit" ]]; then
        echo "$deep_hit"
        return 0
    fi

    echo ""
}

step_e_safe_run_prepare() {
    step "[E] Safe-Run Pre-Flight Check & Rollback Snapshot"

    info "Kernel Root (pwd)        : $(pwd)"
    info "Detected scripts_patches : ${SCRIPTS_DIR:-Not auto-detected}"

    if [[ -n "$SCRIPTS_DIR" && -d "$SCRIPTS_DIR" ]]; then
        local avail_files
        avail_files=$(ls -1 "$SCRIPTS_DIR"/*.patch "$SCRIPTS_DIR"/*.sh 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' ')
        [[ -n "$avail_files" ]] && info "Files inside ${SCRIPTS_DIR}: ${avail_files}"
    fi

    PATCHES=$(sanitize_input "$PATCHES")
    if [[ -z "$PATCHES" ]]; then
        echo -ne "${YELLOW}[USER INPUT]${RESET} PATCHES is empty. Enter .patch file(s) (e.g., susfs_patch_to_4.14.patch) or press Enter for none: "
        read -r PATCHES
        PATCHES=$(sanitize_input "$PATCHES")
    fi

    SCRIPT_SH=$(sanitize_input "$SCRIPT_SH")
    if [[ -z "$SCRIPT_SH" ]]; then
        echo -ne "${YELLOW}[USER INPUT]${RESET} SCRIPT_SH is empty. Enter .sh script(s) (e.g., susfs_inline_hook_patches.sh) or press Enter for none: "
        read -r SCRIPT_SH
        SCRIPT_SH=$(sanitize_input "$SCRIPT_SH")
    fi

    if [[ -z "$PATCHES" && -z "$SCRIPT_SH" ]]; then
        abort_script "Both PATCHES and SCRIPT_SH are empty. Nothing to apply."
    fi

    # Validate, chmod +x, and dry-run every .patch file
    for p in $PATCHES; do
        local resolved_p
        resolved_p=$(resolve_asset_path "$p")
        if [[ -z "$resolved_p" ]]; then
            abort_script "Patch file '${p}' not found anywhere under $(pwd), '${SCRIPTS_DIR:-scripts_patches}', or parent directories."
        fi

        chmod +x "$resolved_p" 2>/dev/null || true
        info "Running dry-run check on patch: ${resolved_p}"
        local check_err
        check_err=$(git apply --check "$resolved_p" 2>&1)
        if [[ $? -ne 0 ]]; then
            err "Dry-run failed for '${resolved_p}':"
            echo -e "${RED}${check_err}${RESET}"
            abort_script "Step [E] safe-run check failed: '${resolved_p}' will not apply cleanly. Zero files were modified."
        fi
        ok "Dry-run passed (chmod +x set): ${resolved_p}"
    done

    # Validate and chmod +x every .sh script
    for s in $SCRIPT_SH; do
        local resolved_s
        resolved_s=$(resolve_asset_path "$s")
        if [[ -z "$resolved_s" ]]; then
            abort_script "Hook script '${s}' not found anywhere under $(pwd), '${SCRIPTS_DIR:-scripts_patches}', or parent directories."
        fi

        if ! chmod +x "$resolved_s"; then
            abort_script "Failed to run 'chmod +x ${resolved_s}'."
        fi
        ok "Verified script exists & set executable (chmod +x): ${resolved_s}"
    done

    BACKUP_DIR=$(mktemp -d /tmp/noobie_susfs_backup.XXXXXX)
    if [[ -d "KernelSU" ]]; then
        cp -a "KernelSU" "${BACKUP_DIR}/"
    fi
    ok "Step [E] passed: All dry-runs succeeded and rollback snapshot is armed."

    if ! ask_confirm "All pre-flight checks (A-E) passed. Proceed to apply patches and scripts?"; then
        rm -rf "$BACKUP_DIR"
        abort_script "Execution cancelled by user prior to applying patches."
    fi
}

# ==============================================================================
# STEP F: Execute .patch and .sh Files with Real-Time Status & Auto-Rollback
# ==============================================================================
step_f_apply_all() {
    step "[F] Applying Patches and Hook Scripts"

    for p in $PATCHES; do
        local resolved_p
        resolved_p=$(resolve_asset_path "$p")
        chmod +x "$resolved_p" 2>/dev/null || true
        info "Applying patch: ${resolved_p} ..."
        if ! git apply --verbose "$resolved_p"; then
            rollback_changes "Failed while applying patch '${resolved_p}'."
        fi
        CHANGES_APPLIED=1
        ok "Applied patch: ${resolved_p}"
    done

    for s in $SCRIPT_SH; do
        local resolved_s
        resolved_s=$(resolve_asset_path "$s")
        chmod +x "$resolved_s"
        info "Executing script: ${resolved_s} ..."
        if ! bash -e "$resolved_s"; then
            rollback_changes "Script '${resolved_s}' exited with a non-zero error code."
        fi
        CHANGES_APPLIED=1
        ok "Executed script: ${resolved_s}"
    done

    if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
        rm -rf "$BACKUP_DIR"
    fi

    echo ""
    echo -e "${GREEN}======================================================================${RESET}"
    echo -e "${GREEN}[SUCCESS] Noobie-SUSFS_Script completed all steps (A -> F) cleanly!${RESET}"
    echo -e "${BOLD}  Patches Applied :${RESET} ${PATCHES:-None}"
    echo -e "${BOLD}  Scripts Executed:${RESET} ${SCRIPT_SH:-None}"
    echo -e "${BOLD}  Next Steps      :${RESET} Run 'git status' to verify modified files, then commit to 'SUSFS-DEC_2.4.0'."
    echo -e "${GREEN}======================================================================${RESET}"
}

# ==============================================================================
# Main Execution Flow
# ==============================================================================
banner
check_kernel_root
step_a_check_ksu
step_bc_check_manual_hooks
step_d_check_configs
step_e_safe_run_prepare
step_f_apply_all