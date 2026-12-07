#!/bin/bash
# MODULE-DESC: install lunex-verify, lunex-gpu-info and lunex-secureboot to PATH
#
# Copies rather than symlinks, so the tools keep working if the repo moves or
# is deleted. Re-running the kit refreshes them.

module_main() {
    step "Command-line tools"

    local tool
    for tool in lunex-verify lunex-gpu-info lunex-secureboot; do
        if [[ -f "$LUNEX_ROOT/bin/$tool" ]]; then
            install_file "$LUNEX_ROOT/bin/$tool" "/usr/local/bin/$tool" 0755
        else
            warn "missing from the repo: bin/$tool"
        fi
    done

    # A wrapper, not a copy: lunex-setup needs lib/ and modules/ beside it.
    # It records where the checkout is, so the hints the other tools print
    # ("sudo lunex-setup --only 20-nvidia") work from any directory. If the
    # checkout is later moved or deleted it says so plainly instead of failing
    # with a confusing missing-file error.
    write_file /usr/local/bin/lunex-setup 0755 <<EOF
#!/bin/sh
# Installed by lunex. Runs lunex-setup from the checkout it was installed from.
LUNEX_CHECKOUT="${LUNEX_ROOT}"
if [ ! -x "\$LUNEX_CHECKOUT/lunex-setup" ]; then
    echo "lunex: the checkout this was installed from is gone:" >&2
    echo "       \$LUNEX_CHECKOUT" >&2
    echo "       Clone it again and re-run ./lunex-setup from there." >&2
    exit 1
fi
exec "\$LUNEX_CHECKOUT/lunex-setup" "\$@"
EOF

    ok "installed to /usr/local/bin"
    note "lunex-setup       re-run the kit (points at $LUNEX_ROOT)"
    note "lunex-verify      check that everything works (run after a reboot)"
    note "lunex-gpu-info    show the graphics stack in detail"
    note "lunex-secureboot  enroll a key, only if a module ends up unsigned"
}
