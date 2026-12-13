#!/usr/bin/env bash
# ==============================================================================
# susfs_baka.sh — Anchor-Safe BakaSU + SUSFS v2.4.0 Integrator (A32 MT6768)
# ==============================================================================
set -euo pipefail

HOOKS_OUT_DIR="/root/Noobie/A32/MTK6768/susfs_hooks"
BACKUP_DIR="${HOOKS_OUT_DIR}/bkup"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RED='\033[1;31m'
GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
RESET='\033[0m'

info() { echo -e "${BLUE}[INFO]${RESET} $1"; }
ok()   { echo -e "${GREEN}[OK]${RESET}   $1"; }
warn() { echo -e "${YELLOW}[WARN]${RESET} $1"; }
err()  { echo -e "${RED}[ERR]${RESET}  $1" >&2; }

rollback() {
    local msg="$1"
    err "$msg"
    warn "Rolling back modified files from ${BACKUP_DIR}..."
    if [[ -d "$BACKUP_DIR" ]]; then
        cp -a "${BACKUP_DIR}/." . 2>/dev/null || true
    fi
    rm -f fs/bakasu_preinit.h include/linux/susfs_ksu.h scripts/bakasu_preinit.mk scripts/prepare_bakasu.sh
    err "Rollback complete. Working tree restored to pre-patch state."
    exit 1
}

# 1. Verify Kernel Root & Upstream SUSFS Core Files
if [[ ! -f "Makefile" || ! -d "fs" || ! -d "kernel" || ! -d "drivers" ]]; then
    err "Run this script from the root of your kernel source tree."
    exit 1
fi

CORE_PATCH="${SCRIPT_DIR}/susfs_patch_to_4.14.patch"
for req in fs/susfs.c include/linux/susfs.h include/linux/susfs_def.h; do
    if [[ ! -s "$req" ]]; then
        if [[ -f "$CORE_PATCH" ]]; then
            warn "Missing '$req' — importing upstream SUSFS core files from ${CORE_PATCH}..."
            git apply --whitespace=nowarn \
                --include=fs/susfs.c \
                --include=include/linux/susfs.h \
                --include=include/linux/susfs_def.h \
                "$CORE_PATCH" || { err "Failed to import SUSFS core files."; exit 1; }
            break
        else
            err "Missing upstream SUSFS core file: '$req'. Import SUSFS v2.4.0 core files first."
            exit 1
        fi
    fi
done

BAKASU_HOOK_FILES=(
    "fs/susfs.c"
    "include/linux/susfs.h"
    "include/linux/susfs_def.h"
    "include/linux/susfs_ksu.h"
    "fs/bakasu_preinit.h"
    "drivers/input/input.c"
    "fs/exec.c"
    "fs/open.c"
    "fs/read_write.c"
    "fs/stat.c"
    "kernel/reboot.c"
    "kernel/sys.c"
    "scripts/Makefile.build"
    "scripts/bakasu_preinit.mk"
    "scripts/prepare_bakasu.sh"
)

CORE_SUSFS_HOOK_FILES=(
    "block/ioprio.c"
    "fs/Makefile"
    "fs/namei.c"
    "fs/namespace.c"
    "fs/notify/fdinfo.c"
    "fs/proc/base.c"
    "fs/proc/cmdline.c"
    "fs/proc/fd.c"
    "fs/proc/task_mmu.c"
    "fs/proc_namespace.c"
    "fs/readdir.c"
    "fs/statfs.c"
    "fs/super.c"
    "kernel/kallsyms.c"
    "mm/memory.c"
    "security/selinux/avc.c"
    "security/selinux/hooks.c"
    "security/selinux/selinuxfs.c"
)

# 2. Backup All Existing Hooked Files BEFORE Making Any Changes
info "Backing up pre-patch SUSFS hooked files to ${BACKUP_DIR}..."
rm -rf "$BACKUP_DIR"
mkdir -p "$BACKUP_DIR"
for f in "${BAKASU_HOOK_FILES[@]}" "${CORE_SUSFS_HOOK_FILES[@]}"; do
    if [[ -f "$f" ]]; then
        mkdir -p "${BACKUP_DIR}/$(dirname "$f")"
        cp -a "$f" "${BACKUP_DIR}/${f}"
    fi
done
ok "Backup saved at ${BACKUP_DIR}"

# 3. Pre-Flight Safety Checks for Incompatible Legacy Hooks
info "Checking for incompatible legacy SELinux / priority hooks..."
if [[ -e "fs/susfs_priority.c" ]]; then
    warn "Removing obsolete fs/susfs_priority.c (merged into SUSFS v2.4.0 core)"
    rm -f "fs/susfs_priority.c"
    sed -i '/susfs_priority\.o/d' fs/Makefile 2>/dev/null || true
fi

if grep -qE 'susfs_selinux_setprocattr|ksu_selinux_hide_running' security/selinux/hooks.c 2>/dev/null; then
    rollback "Outdated manual SELinux hook found in security/selinux/hooks.c (incompatible with BakaSU auto SELinux hide)."
fi
if grep -qE 'my_write_context|my_write_access|fake_status_initialize_key|ksu_selinux_hide_running' security/selinux/selinuxfs.c 2>/dev/null; then
    rollback "Outdated manual SELinux hook found in security/selinux/selinuxfs.c (incompatible with BakaSU auto SELinux hide)."
fi

# 4. Anchor-Based Injection (Zero Line-Offset Failures, Idempotent & Duplicate-Safe)
info "Integrating A32 SUSFS core fixes and BakaSU hooks via anchor matching..."

if ! python3 - <<'PY'
import os, re, sys

def read_file(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        return f.read()

def write_file(path, content):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)

def strip_manual_hooks(src):
    src = re.sub(
        r'\n?#ifdef CONFIG_KSU_MANUAL_HOOK\b(?:(?!#else|#endif)[\s\S])*?#endif[^\n]*\n?',
        '\n',
        src
    )
    src = re.sub(
        r'#ifdef CONFIG_KSU_MANUAL_HOOK\b[\s\S]*?#else\n([\s\S]*?)#endif[^\n]*\n?',
        r'\1',
        src
    )
    return src

# ------------------------------------------------------------------------------
# A. Create New BakaSU Integration Files
# ------------------------------------------------------------------------------
write_file("fs/bakasu_preinit.h", """/* SPDX-License-Identifier: GPL-2.0 */
/* Included by exec.c after its private struct user_arg_ptr definition. */
#ifndef _FS_BAKASU_PREINIT_H
#define _FS_BAKASU_PREINIT_H

extern int ksu_setup_preinit_file(struct filename **filename_ptr,
\t\t\t\tstruct user_arg_ptr *argv);

static void bakasu_preinit_close(int *fd)
{
\tif (*fd >= 0) {
\t\t__close_fd(current->files, *fd);
\t\t*fd = -1;
\t}
}

static struct filename *bakasu_preinit_prepare(struct filename *original,
\t\t\t\tstruct user_arg_ptr *argv, int *runner_fd)
{
\tstruct filename *scratch;
\tchar expected[32];
\tint fd;

\tif (current->pid != 1 || IS_ERR_OR_NULL(original) ||
\t    strcmp(original->name, "/system/bin/init"))
\t\treturn NULL;

\t/* getname_kernel() embeds this short name in a names_cache allocation. */
\tBUILD_BUG_ON(PATH_MAX - offsetof(struct filename, iname) < sizeof(expected));
\tscratch = getname_kernel(original->name);
\tif (IS_ERR(scratch))
\t\treturn NULL;

\t/*
\t * Upstream overwrites in place without appending a NUL. Reserve and zero
\t * enough space for /proc/self/fd/ plus any nonnegative int descriptor.
\t * Never pass the caller's original (possibly audited/shared) filename.
\t */
\tmemset((char *)scratch->name, 0, sizeof(expected));
\tstrlcpy((char *)scratch->name, original->name, sizeof(expected));
\tfd = ksu_setup_preinit_file(&scratch, argv);
\tif (fd < 0) {
\t\tputname(scratch);
\t\treturn NULL;
\t}

\tsnprintf(expected, sizeof(expected), "/proc/self/fd/%d", fd);
\tif (strcmp(scratch->name, expected)) {
\t\t/* A successful upstream setup transfers a live runner fd to us. */
\t\tbakasu_preinit_close(&fd);
\t\tputname(scratch);
\t\tpr_warn("BakaSU: unexpected preinit filename, booting init directly\\n");
\t\treturn NULL;
\t}

\t*runner_fd = fd;
\treturn scratch;
}

#endif
""")

write_file("include/linux/susfs_ksu.h", """/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _LINUX_SUSFS_KSU_H
#define _LINUX_SUSFS_KSU_H

#include <linux/types.h>

struct cred;
struct file;
struct page;

/* Native BakaSU APIs; keep the submodule's sources unmodified. */
#ifdef CONFIG_KSU
int ksu_handle_sys_read(unsigned int fd, char __user **buf, size_t *count);
#endif

#ifdef CONFIG_KSU_SUSFS
#define SUSFS_KSU_INSTALL_MAGIC1 0xDEADBEEF
extern struct cred *ksu_cred;
bool susfs_is_current_ksu_domain(void);
int ksu_handle_sys_reboot(int magic1, int magic2, unsigned int cmd,
\t\t\t  void __user **arg);

/*
 * SELinux hide: BakaSU hooks selinuxfs and setprocattr itself on 4.14
 * (its "auto" mode), so the kernel has no SELinux hide hooks of its own.
 */
#endif
#endif
""")

write_file("scripts/bakasu_preinit.mk", """# SPDX-License-Identifier: GPL-2.0
# Loaded after upstream Kbuild, only for drivers/kernelsu with SUSFS enabled.
ifeq ($(filter preinit/preinit.o preinit/blob.o,$(kernelsu-objs)),preinit/preinit.o preinit/blob.o)
ifeq ($(strip $(KSU_SYSCALL_NO_TARGET)),)
$(error BakaSU preinit requires the upstream syscall header generator)
endif
# Upstream registers this object after its generic generated-header dependencies.
$(obj)/preinit/preinit.o: $(KSU_SYSCALL_NO_TARGET)
else
$(error BakaSU preinit is required; install target UAPI headers before building)
endif
""")

write_file("scripts/prepare_bakasu.sh", """#!/bin/sh
# Validate the unmodified upstream submodule and the parent-kernel integration.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
KSU="$ROOT/KernelSU"

case "${1:---check}" in
  --check) ;;
  *) echo "Usage: $0 [--check]" >&2; exit 2 ;;
esac

git -C "$KSU" rev-parse --verify HEAD >/dev/null
source_status=$(git -C "$KSU" status --porcelain --untracked-files=normal)
if [ -n "$source_status" ]; then
  echo "BakaSU must match its upstream commit; preserve local edits before building" >&2
  exit 1
fi

grep -q 'int ksu_setup_preinit_file(struct filename \\*\\*filename_ptr, struct user_arg_ptr \\*argv_user)' \\
  "$KSU/kernel/preinit/preinit.c" || {
  echo "BakaSU SUSFS preinit setup API changed; review the kernel adapter" >&2
  exit 1
}
grep -q 'KSU_SYSCALL_NO_TARGET :=' \\
  "$KSU/kernel/tools/code_generation/syscall_no/syscall_no.mk" || {
  echo "BakaSU syscall generator changed; review the kernel build dependency" >&2
  exit 1
}
test -s "$KSU/kernel/preinit/runner/runner.c"
test -s "$KSU/kernel/tools/code_generation/preinit_runner/preinit_runner.mk"

if grep -q 'susfs_selinux_setprocattr\\|ksu_selinux_hide_running' \\
  "$ROOT/security/selinux/hooks.c"; then
  echo "Parent still has the manual SELinux setprocattr hook" >&2
  exit 1
fi
for hook in my_write_context my_write_access fake_status_initialize_key \\
            ksu_selinux_hide_running fake_status initialize_fake_status; do
  if grep -q "$hook" "$ROOT/security/selinux/selinuxfs.c"; then
    echo "Parent still has the manual SELinux hook '$hook'" >&2
    exit 1
  fi
done
if grep -q 'my_setprocattr\\|my_write_context\\|my_write_access\\|initialize_fake_status\\|ksu_selinux_hide_running' \\
  "$ROOT/include/linux/susfs_ksu.h"; then
  echo "Parent still declares the manual SELinux hook API" >&2
  exit 1
fi

test -s "$KSU/kernel/feature/selinux_hide/selinux_hide_auto.c"
for api in susfs_add_sus_type susfs_add_sus_avd_allowed_by_type; do
  grep -q "$api" "$KSU/kernel/selinux/sepolicy.c" || {
    echo "BakaSU auto SELinux hide does not use '$api'; review the kernel core" >&2
    exit 1
  }
  grep -q "$api" "$ROOT/fs/susfs.c" || {
    echo "SUSFS core does not export '$api' required by BakaSU" >&2
    exit 1
  }
done

for cmd in CMD_SUSFS_SET_PRIORITY_UID_FILTER CMD_SUSFS_SET_SUS_PATH_UID_FILTER; do
  grep -q "$cmd" "$KSU/kernel/supercall/dispatch.c" || {
    echo "BakaSU does not dispatch '$cmd'; review the SUSFS core" >&2
    exit 1
  }
done
for parser in susfs_parse_priority_app_strings susfs_parse_sus_path_app_strings; do
  grep -q "$parser" "$KSU/kernel/manager/throne_tracker.c" || {
    echo "BakaSU does not call '$parser'; review the SUSFS package tracker" >&2
    exit 1
  }
  grep -q "$parser" "$ROOT/fs/susfs.c" || {
    echo "SUSFS core does not provide '$parser' required by BakaSU" >&2
    exit 1
  }
done
grep -q 'CMD_SUSFS_SET_PRIORITY_UID_FILTER' "$ROOT/kernel/reboot.c" && {
  echo "Parent still intercepts CMD_SUSFS_SET_PRIORITY_UID_FILTER" >&2
  exit 1
}

test ! -e "$ROOT/fs/susfs_priority.c"
if grep -q 'susfs_priority\\.o' "$ROOT/fs/Makefile"; then
  echo "fs/Makefile still builds the removed susfs_priority.o" >&2
  exit 1
fi
grep -q 'CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER' "$ROOT/kernel/sys.c"
grep -q 'CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER' "$ROOT/block/ioprio.c"
grep -q 'susfs_set_priority_uid_filter' "$ROOT/fs/susfs.c"
grep -q 'susfs_set_sus_path_uid_filter' "$ROOT/fs/susfs.c"

grep -q 'SUSFS_KERNEL_READ_NEW' "$ROOT/fs/Makefile"
grep -q 'SUSFS_KERNEL_READ_NEW' "$ROOT/fs/susfs.c"
grep -q 'SUSFS_VERSION "v2.4.0"' "$ROOT/include/linux/susfs.h"

test -s "$KSU/kernel/preinit/runner/runner.c"
grep -q 'int ksu_handle_sys_read(unsigned int fd, char __user \\*\\*buf_ptr, size_t \\*count_ptr)' \\
  "$KSU/kernel/runtime/ksud_integration.c"
grep -q 'KSU_INSTALL_MAGIC1, 0xDEADBEEF' "$KSU/kernel/include/uapi/supercall.h"

printf 'BakaSU upstream: %s\\n' "$(git -C "$KSU" rev-parse HEAD)"
printf 'BakaSU worktree: clean\\n'
printf 'BakaSU integration: parent-kernel preinit, auto SELinux hide, native SUSFS command dispatch; no submodule patches\\n'
printf 'SUSFS core: v2.4.0 (JackA1ltman 4.14 port), priority and sus_path UID filters\\n'
""")

# ------------------------------------------------------------------------------
# B. 0001-a32-susfs-core-fixes (fs/susfs.c & include/linux/susfs.h)
# ------------------------------------------------------------------------------
susfs_c = read_file("fs/susfs.c")
if "susfs_get_data_path(" not in susfs_c:
    susfs_c = susfs_c.rstrip() + """

/* Parent-kernel helper used by the fs/readdir.c sus_path hooks. */
int susfs_get_data_path(struct path *path) {
\treturn kern_path("/data", LOOKUP_FOLLOW, path);
}
"""
    write_file("fs/susfs.c", susfs_c)
    print("[+] Patched fs/susfs.c")
else:
    print("[-] fs/susfs.c already has susfs_get_data_path (skipped)")

susfs_h = read_file("include/linux/susfs.h")
if "getname_safe(" not in susfs_h:
    anchor = "#include <linux/statfs.h>"
    if anchor not in susfs_h:
        sys.exit("Anchor '#include <linux/statfs.h>' not found in include/linux/susfs.h")
    susfs_h = susfs_h.replace(
        anchor,
        anchor + """

#ifndef getname_safe
#define getname_safe(name) (name == NULL ? ERR_PTR(-EINVAL) : getname(name))
#endif
#ifndef putname_safe
#define putname_safe(name) (IS_ERR(name) ? NULL : putname(name))
#endif""",
        1
    )
    write_file("include/linux/susfs.h", susfs_h)
    print("[+] Patched include/linux/susfs.h")
else:
    print("[-] include/linux/susfs.h already has getname_safe (skipped)")

# ------------------------------------------------------------------------------
# C. scripts/Makefile.build
# ------------------------------------------------------------------------------
mk_build = read_file("scripts/Makefile.build")
if "bakasu_preinit.mk" not in mk_build:
    anchor = "include $(kbuild-file)"
    if anchor not in mk_build:
        sys.exit("Anchor 'include $(kbuild-file)' not found in scripts/Makefile.build")
    mk_build = mk_build.replace(
        anchor,
        anchor + """

# Keep BakaSU's upstream sources unchanged; adapt only this built-in SUSFS build.
ifeq ($(CONFIG_KSU_SUSFS),y)
ifeq ($(obj),drivers/kernelsu)
include $(srctree)/scripts/bakasu_preinit.mk
endif
endif""",
        1
    )
    write_file("scripts/Makefile.build", mk_build)
    print("[+] Patched scripts/Makefile.build")
else:
    print("[-] scripts/Makefile.build already patched (skipped)")

# ------------------------------------------------------------------------------
# D. drivers/input/input.c
# ------------------------------------------------------------------------------
input_c = read_file("drivers/input/input.c")
if "ksu_is_input_hook_enabled" not in input_c:
    input_c = re.sub(
        r'#ifdef CONFIG_KSU\s*extern bool ksu_input_hook[\s\S]*?#endif\s*',
        '',
        input_c
    )
    input_c = re.sub(
        r'#ifdef CONFIG_KSU\s*if\s*\(unlikely\(ksu_input_hook\)\)[\s\S]*?#endif\s*',
        '',
        input_c
    )
    anchor_fn = "static void input_handle_event(struct input_dev *dev,"
    if anchor_fn not in input_c:
        sys.exit("Anchor 'input_handle_event' not found in drivers/input/input.c")
    input_c = input_c.replace(
        anchor_fn,
        """#ifdef CONFIG_KSU
extern struct static_key_true ksu_is_input_hook_enabled;
extern int ksu_handle_input_handle_event(unsigned int *type, unsigned int *code, int *value);
#endif

""" + anchor_fn,
        1
    )
    anchor_disp = "int disposition = input_get_disposition(dev, type, code, &value);"
    if anchor_disp not in input_c:
        sys.exit("Anchor 'input_get_disposition' call not found in drivers/input/input.c")
    input_c = input_c.replace(
        anchor_disp,
        anchor_disp + """
#ifdef CONFIG_KSU_SUSFS
\tif (static_branch_unlikely(&ksu_is_input_hook_enabled))
\t\tksu_handle_input_handle_event(&type, &code, &value);
#endif
""",
        1
    )
    write_file("drivers/input/input.c", input_c)
    print("[+] Patched drivers/input/input.c")
else:
    print("[-] drivers/input/input.c already patched (skipped)")

# ------------------------------------------------------------------------------
# E. fs/exec.c (Supports both __do_execve_file and do_execveat_common)
# ------------------------------------------------------------------------------
exec_c = strip_manual_hooks(read_file("fs/exec.c"))
if "bakasu_preinit.h" not in exec_c:
    if "<linux/susfs_def.h>" not in exec_c:
        exec_c = exec_c.replace(
            "#include <linux/vmalloc.h>",
            "#include <linux/vmalloc.h>\n#ifdef CONFIG_KSU_SUSFS\n#include <linux/susfs_def.h>\n#endif",
            1
        )

    has_do_execve_file = "static int __do_execve_file(" in exec_c
    target_fn = "static int __do_execve_file(" if has_do_execve_file else "static int do_execveat_common("
    if target_fn not in exec_c:
        sys.exit("Neither '__do_execve_file' nor 'do_execveat_common' found in fs/exec.c")

    exec_c = exec_c.replace(
        target_fn,
        """#ifdef CONFIG_KSU_SUSFS
extern struct static_key_true ksu_su_compat_enabled;
extern struct static_key_true susfs_is_sdcard_android_data_not_decrypted;
extern int ksu_handle_execveat(int *fd, struct filename **filename_ptr, void *argv,
\t\t\tvoid *envp, int *flags);
extern int ksu_handle_execveat_sucompat(int *fd, struct filename **filename_ptr, void *argv,
\t\t\t\tvoid *envp, int *flags);
extern int ksu_handle_post_execveat_sucompat(int *fd, struct filename **filename_ptr, void *argv,
\t\t\tvoid *envp, int *flags, int *retval);
#include "bakasu_preinit.h"
#endif
""" + target_fn,
        1
    )

    fn_start = exec_c.index(target_fn)
    fn_body = exec_c[fn_start:]

    # 1. Insert local vars and preinit check around IS_ERR(filename)
    m_is_err = re.search(r'(\n[ \t]*if\s*\(\s*IS_ERR\s*\(\s*filename\s*\)\s*\)\s*\n[ \t]*return\s+PTR_ERR\s*\(\s*filename\s*\)\s*;)', fn_body)
    if not m_is_err:
        sys.exit("Anchor 'if (IS_ERR(filename))' not found in fs/exec.c")

    file_cond = "!file && " if has_do_execve_file else ""
    preinit_vars_and_hook = """
#ifdef CONFIG_KSU_SUSFS
\tbool is_su_session = false;
\tstruct filename *preinit_filename = NULL;
\tstruct user_arg_ptr preinit_argv, preinit_envp;
\tint preinit_fd = -1, preinit_exec_fd = 0, preinit_exec_flags = 0;
\tbool preinit_committed = false;
#endif // #ifdef CONFIG_KSU_SUSFS
""" + m_is_err.group(1) + f"""
#ifdef CONFIG_KSU_SUSFS
\tif ({file_cond}filename && current->pid == 1) {{
\t\tstruct filename *runner;

\t\trunner = bakasu_preinit_prepare(filename, &argv, &preinit_fd);
\t\tif (runner) {{
\t\t\tpreinit_filename = filename;
\t\t\tfilename = runner;
\t\t\tpreinit_argv = argv;
\t\t\tpreinit_envp = envp;
\t\t\tpreinit_exec_fd = fd;
\t\t\tpreinit_exec_flags = flags;
\t\t}}
\t}}
retry_exec:
#endif"""
    fn_body = fn_body[:m_is_err.start()] + preinit_vars_and_hook + fn_body[m_is_err.end():]

    # 2. Insert sucompat execveat hook right before unshare_files(&displaced) (or after displaced = NULL;)
    m_unshare = re.search(r'(\n[ \t]*retval\s*=\s*unshare_files\s*\(\s*&displaced\s*\)\s*;)', fn_body)
    if not m_unshare:
        sys.exit("Anchor 'unshare_files(&displaced)' not found in fs/exec.c")
    sucompat_exec_hook = """
#ifdef CONFIG_KSU_SUSFS
\tif (!filename || likely(susfs_is_current_proc_no_su()))
\t\tgoto orig_flow;
\tif (static_branch_likely(&ksu_su_compat_enabled)) {
\t\tif (static_branch_unlikely(&susfs_is_sdcard_android_data_not_decrypted))
\t\t\tis_su_session = !ksu_handle_execveat(&fd, &filename, &argv, &envp, &flags);
\t\telse
\t\t\tis_su_session = !ksu_handle_execveat_sucompat(&fd, &filename, &argv, &envp, &flags);
\t}
orig_flow:
#endif""" + m_unshare.group(1)
    fn_body = fn_body[:m_unshare.start()] + sucompat_exec_hook + fn_body[m_unshare.end():]

    # 3. Insert preinit_committed & post_execveat_sucompat around exec_binprm(bprm)
    m_bprm = re.search(r'(\n[ \t]*retval\s*=\s*exec_binprm\s*\(\s*bprm\s*\)\s*;)(\s*\n[ \t]*if\s*\(\s*retval\s*<\s*0\s*\)\s*\n[ \t]*goto\s+out\s*;)', fn_body)
    if not m_bprm:
        sys.exit("Anchor 'retval = exec_binprm(bprm);' not found in fs/exec.c")
    bprm_hook = m_bprm.group(1) + """
#ifdef CONFIG_KSU_SUSFS
\t/* flush_old_exec() has replaced the old mm: retry is no longer safe. */
\tif (preinit_filename && retval < 0 && !bprm->mm)
\t\tpreinit_committed = true;
#endif""" + m_bprm.group(2) + """

#ifdef CONFIG_KSU_SUSFS
\tif (unlikely(is_su_session))
\t\t(void)ksu_handle_post_execveat_sucompat(&fd, &filename, &argv, &envp, &flags, &retval);
#endif // #ifdef CONFIG_KSU_SUSFS"""
    fn_body = fn_body[:m_bprm.start()] + bprm_hook + fn_body[m_bprm.end():]

    # 4. Free preinit_filename on success path before out_ret:
    out_ret_idx = fn_body.find("out_ret:")
    if out_ret_idx == -1:
        sys.exit("Anchor 'out_ret:' not found in fs/exec.c")
    succ_part = fn_body[:out_ret_idx]
    m_succ_put = re.search(r'(\n[ \t]*if\s*\(\s*filename\s*\)\s*\n[ \t]*putname\s*\(\s*filename\s*\)\s*;)', succ_part)
    if not m_succ_put:
        sys.exit("Anchor 'if (filename) putname(filename);' on success path not found in fs/exec.c")
    succ_part = succ_part[:m_succ_put.end()] + """
#ifdef CONFIG_KSU_SUSFS
\tif (preinit_filename)
\t\tputname(preinit_filename);
#endif""" + succ_part[m_succ_put.end():]
    fn_body = succ_part + fn_body[out_ret_idx:]

    # 5. Handle preinit fallback retry on out_ret:
    file_reset = "\t\t\tfile = NULL;\n" if has_do_execve_file else ""
    m_out_ret = re.search(r'(out_ret:\s*\n[ \t]*if\s*\(\s*filename\s*\)\s*\n[ \t]*putname\s*\(\s*filename\s*\)\s*;\s*\n[ \t]*return\s+retval\s*;)', fn_body)
    if not m_out_ret:
        sys.exit("Anchor 'out_ret: if (filename) putname(filename); return retval;' not found in fs/exec.c")
    out_ret_hook = f"""out_ret:
#ifdef CONFIG_KSU_SUSFS
\tif (preinit_filename) {{
\t\t/* reset_files_struct() must restore the table owning the fd first. */
\t\tbakasu_preinit_close(&preinit_fd);
\t\tputname(filename);
\t\tfilename = preinit_filename;
\t\tpreinit_filename = NULL;
\t\tif (!preinit_committed && !fatal_signal_pending(current)) {{
\t\t\tpr_warn("KernelSU: preinit exec failed (%d), retrying init\\n", retval);
\t\t\tfd = preinit_exec_fd;
\t\t\tflags = preinit_exec_flags;
\t\t\targv = preinit_argv;
\t\t\tenvp = preinit_envp;
{file_reset}\t\t\tis_su_session = false;
\t\t\tgoto retry_exec;
\t\t}}
\t}}
#endif
\tif (filename)
\t\tputname(filename);
\treturn retval;"""
    fn_body = fn_body[:m_out_ret.start()] + out_ret_hook + fn_body[m_out_ret.end():]

    exec_c = exec_c[:fn_start] + fn_body
    write_file("fs/exec.c", exec_c)
    print(f"[+] Patched fs/exec.c ({target_fn.strip('(')})")
else:
    print("[-] fs/exec.c already patched (skipped)")

# ------------------------------------------------------------------------------
# F. fs/open.c
# ------------------------------------------------------------------------------
open_c = strip_manual_hooks(read_file("fs/open.c"))
if "ksu_handle_faccessat" not in open_c:
    if "<linux/susfs_def.h>" not in open_c:
        open_c = open_c.replace(
            "#include <linux/compat.h>",
            "#include <linux/compat.h>\n#ifdef CONFIG_KSU_SUSFS\n#include <linux/susfs_def.h>\n#endif",
            1
        )
    m_facc = re.search(r'(?m)^(SYSCALL_DEFINE3\(faccessat,|long do_faccessat\()', open_c)
    if not m_facc:
        sys.exit("Anchor 'faccessat' not found in fs/open.c")
    open_c = open_c[:m_facc.start()] + """#ifdef CONFIG_KSU_SUSFS
extern struct static_key_true ksu_su_compat_enabled;
extern bool __ksu_is_allow_uid_for_current(uid_t uid);
extern int ksu_handle_faccessat(int *dfd, struct filename **filename, int *mode,
             int *flags);
extern int filename_lookup(int dfd, struct filename *name, unsigned flags,
\t\t\t\tstruct path *path, struct path *root);
#endif
""" + open_c[m_facc.start():]

    anchor_lflags = "\tunsigned int lookup_flags = LOOKUP_FOLLOW;"
    if anchor_lflags not in open_c:
        sys.exit("Anchor 'lookup_flags = LOOKUP_FOLLOW' not found in fs/open.c")
    open_c = open_c.replace(
        anchor_lflags,
        anchor_lflags + """
#ifdef CONFIG_KSU_SUSFS
\tstruct filename *fname = NULL;
#endif""",
        1
    )

    anchor_upa = "retry:\n\tres = user_path_at(dfd, filename, lookup_flags, &path);"
    if anchor_upa not in open_c:
        sys.exit("Anchor 'retry: res = user_path_at' not found in fs/open.c")
    open_c = open_c.replace(
        anchor_upa,
        """retry:
#ifdef CONFIG_KSU_SUSFS
\tfname = getname_flags(filename, lookup_flags, NULL);

\tif (likely(susfs_is_current_proc_no_su()))
\t\tgoto orig_flow;

\tif (static_branch_likely(&ksu_su_compat_enabled)) {
\t\tif (unlikely(__ksu_is_allow_uid_for_current(current_uid().val)))
\t\t\tksu_handle_faccessat(&dfd, &fname, &mode, NULL);
\t}

orig_flow:
\tres = filename_lookup(dfd, fname, lookup_flags, &path, NULL);
\t// no putname(fname) here as filename_lookup() has it done for us already;
#else
\tres = user_path_at(dfd, filename, lookup_flags, &path);
#endif""",
        1
    )
    write_file("fs/open.c", open_c)
    print("[+] Patched fs/open.c")
else:
    print("[-] fs/open.c already patched (skipped)")

# ------------------------------------------------------------------------------
# G. fs/read_write.c
# ------------------------------------------------------------------------------
rw_c = strip_manual_hooks(read_file("fs/read_write.c"))
if "ksu_is_init_rc_hook_enabled" not in rw_c:
    m_read = re.search(r'(?m)^(SYSCALL_DEFINE3\(read,|ssize_t ksys_read\()', rw_c)
    if not m_read:
        sys.exit("Anchor 'read' syscall not found in fs/read_write.c")
    rw_c = rw_c[:m_read.start()] + """#ifdef CONFIG_KSU
#include <linux/susfs_ksu.h>
extern struct static_key_true ksu_is_init_rc_hook_enabled;
#endif
""" + rw_c[m_read.start():]

    anchor_ret_ebadf = "\tssize_t ret = -EBADF;\n\n\tif (f.file) {"
    if anchor_ret_ebadf not in rw_c:
        sys.exit("Anchor 'ssize_t ret = -EBADF;' not found in fs/read_write.c")
    rw_c = rw_c.replace(
        anchor_ret_ebadf,
        """\tssize_t ret = -EBADF;

#ifdef CONFIG_KSU
\tif (static_branch_unlikely(&ksu_is_init_rc_hook_enabled))
\t\tksu_handle_sys_read(fd, &buf, &count);
#endif
\tif (f.file) {""",
        1
    )
    write_file("fs/read_write.c", rw_c)
    print("[+] Patched fs/read_write.c")
else:
    print("[-] fs/read_write.c already patched (skipped)")

# ------------------------------------------------------------------------------
# H. fs/stat.c
# ------------------------------------------------------------------------------
stat_c = strip_manual_hooks(read_file("fs/stat.c"))
if "ksu_handle_vfs_fstat" not in stat_c:
    anchor_stat_inc = "#ifdef CONFIG_KSU_SUSFS_SUS_KSTAT"
    if anchor_stat_inc not in stat_c:
        anchor_stat_inc = '#include "internal.h"'
    stat_c = stat_c.replace(
        anchor_stat_inc,
        """#ifdef CONFIG_KSU_SUSFS
extern struct static_key_true ksu_is_init_rc_hook_enabled;
extern void ksu_handle_vfs_fstat(int fd, loff_t *kstat_size_ptr);
extern struct static_key_true ksu_su_compat_enabled;
extern bool __ksu_is_allow_uid_for_current(uid_t uid);
extern int ksu_handle_stat(int *dfd, struct filename **filename, int *flags);
#endif

""" + anchor_stat_inc,
        1
    )

    anchor_getattr = "\t\terror = vfs_getattr(&f.file->f_path, stat,\n\t\t\t\t    request_mask, query_flags);"
    if anchor_getattr not in stat_c:
        sys.exit("Anchor 'vfs_getattr' in vfs_statx_fd not found in fs/stat.c")
    stat_c = stat_c.replace(
        anchor_getattr,
        anchor_getattr + """
#ifdef CONFIG_KSU_SUSFS
\t\tif (!error && static_branch_unlikely(&ksu_is_init_rc_hook_enabled))
\t\t\tksu_handle_vfs_fstat(fd, &stat->size);
#endif // #ifdef CONFIG_KSU_SUSFS
""",
        1
    )

    anchor_statx_lflags = "\tunsigned int lookup_flags = LOOKUP_FOLLOW | LOOKUP_AUTOMOUNT;"
    if anchor_statx_lflags not in stat_c:
        sys.exit("Anchor 'lookup_flags' in vfs_statx not found in fs/stat.c")
    stat_c = stat_c.replace(
        anchor_statx_lflags,
        anchor_statx_lflags + """
#ifdef CONFIG_KSU_SUSFS
\tstruct filename *fname = NULL;
\textern int filename_lookup(int dfd, struct filename *name, unsigned flags,
\t\t\t\t\tstruct path *path, struct path *root);
#endif""",
        1
    )

    anchor_statx_retry = "retry:\n\terror = user_path_at(dfd, filename, lookup_flags, &path);"
    if anchor_statx_retry not in stat_c:
        sys.exit("Anchor 'retry: error = user_path_at' not found in fs/stat.c")
    stat_c = stat_c.replace(
        anchor_statx_retry,
        """retry:
#ifdef CONFIG_KSU_SUSFS
\tfname = getname_flags(filename, lookup_flags, NULL);

\tif (likely(susfs_is_current_proc_no_su()))
\t\tgoto orig_flow;

\tif (static_branch_likely(&ksu_su_compat_enabled)) {
\t\tif (unlikely(__ksu_is_allow_uid_for_current(current_uid().val)))
\t\t\tksu_handle_stat(&dfd, &fname, &flags);
\t}

orig_flow:
\terror = filename_lookup(dfd, fname, lookup_flags, &path, NULL);
\t// no putname(fname) here as filename_lookup() has it done for us already;
#else
\terror = user_path_at(dfd, filename, lookup_flags, &path);
#endif""",
        1
    )
    write_file("fs/stat.c", stat_c)
    print("[+] Patched fs/stat.c")
else:
    print("[-] fs/stat.c already patched (skipped)")

# ------------------------------------------------------------------------------
# I. kernel/reboot.c
# ------------------------------------------------------------------------------
reboot_c = strip_manual_hooks(read_file("kernel/reboot.c"))
if "SUSFS_KSU_INSTALL_MAGIC1" not in reboot_c:
    anchor_reb = "SYSCALL_DEFINE4(reboot, int, magic1, int, magic2, unsigned int, cmd,"
    if anchor_reb not in reboot_c:
        sys.exit("Anchor 'SYSCALL_DEFINE4(reboot' not found in kernel/reboot.c")
    reboot_c = reboot_c.replace(
        anchor_reb,
        """#ifdef CONFIG_KSU_SUSFS
#include <linux/susfs.h>
#include <linux/susfs_ksu.h>
#endif

""" + anchor_reb,
        1
    )

    anchor_cap = "\t/* We only trust the superuser with rebooting the system. */"
    if anchor_cap not in reboot_c:
        anchor_cap = "\tif (!ns_capable(pid_ns->user_ns, CAP_SYS_BOOT))"
    if anchor_cap not in reboot_c:
        sys.exit("Anchor 'CAP_SYS_BOOT' not found in kernel/reboot.c")
    reboot_c = reboot_c.replace(
        anchor_cap,
        """#ifdef CONFIG_KSU_SUSFS
\t/* SUSFS inline hook: KernelSU and SUSFS commands (BakaSU handles them all,
\t * including the priority UID filter). */
\tif (system_state == SYSTEM_RUNNING &&
\t    (u32)magic1 == SUSFS_KSU_INSTALL_MAGIC1)
\t\treturn ksu_handle_sys_reboot(magic1, magic2, cmd, &arg);
#endif

""" + anchor_cap,
        1
    )
    write_file("kernel/reboot.c", reboot_c)
    print("[+] Patched kernel/reboot.c")
else:
    print("[-] kernel/reboot.c already patched (skipped)")

# ------------------------------------------------------------------------------
# J. kernel/sys.c (ksu_handle_setresuid)
# ------------------------------------------------------------------------------
sys_c = strip_manual_hooks(read_file("kernel/sys.c"))
if "ksu_handle_setresuid" not in sys_c:
    m_setres = re.search(r'(?m)^(SYSCALL_DEFINE3\(setresuid,|long __sys_setresuid\()', sys_c)
    if not m_setres:
        sys.exit("Anchor 'setresuid' not found in kernel/sys.c")
    sys_c = sys_c[:m_setres.start()] + """#ifdef CONFIG_KSU
extern int ksu_handle_setresuid(uid_t ruid, uid_t euid, uid_t suid);
#endif

""" + sys_c[m_setres.start():]

    setres_pos = sys_c.find("ksu_handle_setresuid")
    commit_pos = sys_c.find("\treturn commit_creds(new);", setres_pos)
    if commit_pos == -1:
        sys.exit("Anchor 'return commit_creds(new);' in setresuid not found in kernel/sys.c")
    hook_block = """#ifdef CONFIG_KSU_SUSFS
\tretval = ksu_handle_setresuid(ruid, euid, suid);
\tif (retval)
\t\tgoto error;
#endif
"""
    sys_c = sys_c[:commit_pos] + hook_block + sys_c[commit_pos:]
    write_file("kernel/sys.c", sys_c)
    print("[+] Patched kernel/sys.c")
else:
    print("[-] kernel/sys.c already has ksu_handle_setresuid (skipped)")
PY
then
    rollback "Anchor-based hook injection failed. See error message above."
fi

chmod +x scripts/prepare_bakasu.sh 2>/dev/null || true
ok "All A32 SUSFS + BakaSU hooks integrated cleanly."

# 5. Export All SUSFS Hooked Files to /root/Noobie/A32/MTK6768/susfs_hooks/
info "Exporting all SUSFS hooked files to ${HOOKS_OUT_DIR}..."
for f in "${BAKASU_HOOK_FILES[@]}" "${CORE_SUSFS_HOOK_FILES[@]}"; do
    if [[ -f "$f" ]]; then
        mkdir -p "${HOOKS_OUT_DIR}/$(dirname "$f")"
        cp -a "$f" "${HOOKS_OUT_DIR}/${f}"
    fi
done
ok "Exported all hooked files to ${HOOKS_OUT_DIR}"

# 6. Export Unified Clean Patch to bakasu_susfs.patch
git add -N fs/bakasu_preinit.h include/linux/susfs_ksu.h scripts/bakasu_preinit.mk scripts/prepare_bakasu.sh 2>/dev/null || true
git diff "${BAKASU_HOOK_FILES[@]}" > "${HOOKS_OUT_DIR}/bakasu_susfs.patch" 2>/dev/null || true
ok "Generated clean device-aligned patch at ${HOOKS_OUT_DIR}/bakasu_susfs.patch"

# 7. Run BakaSU Integration Validator if KernelSU/ is present
if [[ -d "KernelSU" && -x "scripts/prepare_bakasu.sh" ]]; then
    info "Running scripts/prepare_bakasu.sh --check..."
    scripts/prepare_bakasu.sh --check || warn "prepare_bakasu.sh reported warnings; review output above."
fi

ok "Done! Pre-patch backup: ${BACKUP_DIR} | Hooked files snapshot: ${HOOKS_OUT_DIR}"