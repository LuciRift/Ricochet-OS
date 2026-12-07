#!/bin/bash
# scripts/lint.sh -- check every script in the kit before it touches a machine.
#
# Safe to run anywhere bash exists, including Git Bash on Windows, so a syntax
# error never reaches the Zorin box. Run it after every edit.
#
#   ./scripts/lint.sh

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ -t 1 ]]; then GRN=$'\033[32m'; RED=$'\033[31m'; YEL=$'\033[33m'; R=$'\033[0m'
else GRN=''; RED=''; YEL=''; R=''; fi

fail=0
checked=0

targets=(lunex-setup)
while IFS= read -r f; do targets+=("$f"); done < <(find lib modules bin scripts -type f 2>/dev/null | sort)
targets+=(files/usr/lib/systemd/user-environment-generators/60-lunex-nvidia)

for f in "${targets[@]}"; do
    [[ -f "$f" ]] || continue
    checked=$((checked+1))

    # 1. No CRLF. A single \r makes the shebang unusable on Linux and the
    #    error message ("bad interpreter") does not mention line endings.
    if grep -qU $'\r' "$f" 2>/dev/null; then
        printf '%sCRLF%s   %s\n' "$RED" "$R" "$f"; fail=1
    fi

    # 2. Syntax. /bin/sh files are checked with sh, the rest with bash.
    if head -1 "$f" | grep -q '^#!/bin/sh'; then
        if ! sh -n "$f" 2>/dev/null; then
            printf '%sSYNTAX%s %s\n' "$RED" "$R" "$f"; sh -n "$f"; fail=1
        fi
    elif ! bash -n "$f" 2>/dev/null; then
        printf '%sSYNTAX%s %s\n' "$RED" "$R" "$f"; bash -n "$f"; fail=1
    fi

    # 3. Shebang present.
    head -1 "$f" | grep -q '^#!' || { printf '%sSHEBANG%s missing in %s\n' "$RED" "$R" "$f"; fail=1; }

    # 4. Strict mode. lib/ and modules/ files are SOURCED, never executed:
    #    lunex-setup already runs each module inside a subshell that has
    #    set -euo pipefail, and setting it again in a sourced file would
    #    leak the option into the caller. Only standalone scripts need it.
    case "$f" in
        lib/*|modules/*) : ;;
        *) grep -qE '^set -[eu]' "$f" || printf '%sNO set -e%s %s
' "$YEL" "$R" "$f" ;;
    esac
done

# 5. Every module must define module_main, or lunex-setup silently does
#    nothing for it.
for m in modules/*.sh; do
    [[ -f "$m" ]] || continue
    grep -q '^module_main()' "$m" || { printf '%sNO module_main%s %s\n' "$RED" "$R" "$m"; fail=1; }
    grep -q '^# MODULE-DESC:' "$m" || printf '%sNO MODULE-DESC%s %s\n' "$YEL" "$R" "$m"
done

# 6. Executables that need the exec bit. Git on Windows does not always carry
#    it, and live-build-style silent skipping is not a thing here, but a
#    non-executable lunex-setup is still a confusing failure.
for f in lunex-setup bin/* scripts/*.sh files/usr/lib/systemd/user-environment-generators/*; do
    [[ -f "$f" ]] || continue
    [[ -x "$f" ]] || printf '%sNOT EXEC%s %s   (git update-index --chmod=+x %s)\n' "$YEL" "$R" "$f" "$f"
done

# 7. shellcheck, when available.
if command -v shellcheck >/dev/null 2>&1; then
    printf '\nshellcheck:\n'
    # SC1090/SC1091: dynamic sources are deliberate.
    # SC2034: detect.sh declares variables other files consume.
    shellcheck -x -e SC1090,SC1091,SC2034 "${targets[@]}" || fail=1
else
    printf '\n%sshellcheck not installed%s -- install it on the Zorin box for a deeper check:\n' "$YEL" "$R"
    printf '  sudo apt install shellcheck && ./scripts/lint.sh\n'
fi

printf '\n'
if (( fail )); then
    printf '%s%d file(s) checked, problems found.%s\n' "$RED" "$checked" "$R"
    exit 1
fi
printf '%s%d file(s) checked, no errors.%s\n' "$GRN" "$checked" "$R"
