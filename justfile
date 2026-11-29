set shell := ["bash", "-eu", "-o", "pipefail", "-c"]
set positional-arguments

# Git pathspecs shared by formatting and checking (includes untracked files).
nix_files := "'*.nix' ':(exclude)modules/hosts/*/_hardware-configuration.nix'"
oxfmt_files := "'*.md' '*.json' '*.yaml' '*.yml' '*.toml'"
bash_files := "'*.sh' '*.bash' 'scripts/bootstrap-dotfiles'"

# Match scheduled Nix garbage collection: retain 30 days of generations.
gc_args := "--delete-older-than 30d"

# List available recipes
default:
    @just --list

# Use SSH authentication for this repository's origin
remote-ssh:
    git remote set-url origin git@github.com:pszponder/nixconfig.git

# Set up dotfiles and SSH keys after activating the system configuration
bootstrap *args:
    bash scripts/bootstrap-dotfiles --with-ssh "$@"

# Generate hardware configuration from the installed system before the first rebuild
bootstrap-hardware host:
    bash scripts/bootstrap-hardware.sh "$1"

# Prepare a new x86_64 UEFI dev host from a live installer or an SSH-accessible Linux system
new-dev-host host target public_key scan_mode layout disk="":
    bash scripts/new-dev-host.sh "$@"

# Apply dotfiles from an existing checkout or clone the default repository
bootstrap-dotfiles *args:
    bash scripts/bootstrap-dotfiles "$@"

# Enroll and verify a local fingerprint after activating fprintd (run without sudo)
fingerprint-setup finger="right-index-finger":
    bash scripts/fingerprint-setup.sh "$1"

# Format supported tracked and new files, excluding generated files
fmt:
    git ls-files --cached --others --exclude-standard -z -- {{ nix_files }} | xargs -0 -r nixfmt
    git ls-files --cached --others --exclude-standard -z -- {{ oxfmt_files }} | xargs -0 -r oxfmt --write --
    git ls-files --cached --others --exclude-standard -z -- {{ bash_files }} | xargs -0 -r shfmt -ln bash -s -w

# Check formatting without changing files
fmt-check:
    git ls-files --cached --others --exclude-standard -z -- {{ nix_files }} | xargs -0 -r nixfmt --check
    git ls-files --cached --others --exclude-standard -z -- {{ oxfmt_files }} | xargs -0 -r oxfmt --check --
    git ls-files --cached --others --exclude-standard -z -- {{ bash_files }} | xargs -0 -r shfmt -ln bash -s -d

# Lint Nix and Bash files, excluding generated files and Zsh scripts
lint:
    statix check . --ignore 'modules/hosts/*/_hardware-configuration.nix'
    git ls-files --cached --others --exclude-standard -z -- {{ nix_files }} | xargs -0 -r deadnix --fail
    git ls-files --cached --others --exclude-standard -z -- {{ bash_files }} | xargs -0 -r shellcheck --shell=bash

# Validate flake outputs
check:
    nix flake check

# Run formatting, linting, and flake checks
validate: fmt-check lint check

# Fix formatting, then run all validation checks
ok: fmt validate

# Build a host without activating it; creates ./result
build host=`hostname`:
    nix build .#nixosConfigurations.{{ quote(host) }}.config.system.build.toplevel --out-link ./result

# Build and compare packages with the currently running local system
diff host=`hostname`: (build host)
    nix store diff-closures /run/current-system ./result

# Build and preview activation changes without applying them
preview host=`hostname`:
    sudo nixos-rebuild dry-activate --flake .#{{ quote(host) }}

# Activate temporarily, preserving the current boot default
[confirm("Build and temporarily activate the system configuration? [y/N]")]
test host=`hostname`:
    sudo nixos-rebuild test --flake .#{{ quote(host) }}

# Confirm, build, and activate as the boot default
[confirm("Build and activate the system configuration? [y/N]")]
switch host=`hostname`:
    sudo nixos-rebuild switch --flake .#{{ quote(host) }}

# Update an existing NixOS system over SSH, keeping its disk layout and data
[confirm("Apply the requested rebuild action to the existing NixOS system over SSH? [y/N]")]
deploy host target action="switch" build_host="":
    bash scripts/deploy.sh "$1" "$2" "$3" "$4"

# Confirm, update all flake inputs, build, and activate
[confirm("Update all flake inputs, build, and activate the system configuration? [y/N]")]
up host=`hostname`:
    nix flake update
    sudo nixos-rebuild switch --flake .#{{ quote(host) }}

# Update flake.lock; optionally name specific inputs
update *inputs:
    nix flake update "$@"

# Show system profile generations
history:
    nix profile history --profile /nix/var/nix/profiles/system

# Explore this checkout's flake outputs interactively
repl:
    nix repl .

# List automatic garbage collection roots
gc-roots:
    ls -l /nix/var/nix/gcroots/auto/

# Preview cleanup without deleting generations or store paths
gc-preview:
    sudo nix-collect-garbage --dry-run {{ gc_args }}

# Confirm pruning generations older than 30 days and collecting garbage
[confirm("Prune generations older than 30 days and collect garbage? [y/N]")]
gc:
    sudo nix-collect-garbage {{ gc_args }}

# Test a fresh installation and generation switch on a disposable VM disk
install-test host=`hostname`:
    nix build --no-link -L ".#checks.x86_64-linux.${1}-install"

# Clean install over SSH: erase the configured target disk and install NixOS
[confirm("Erase the configured disk on the SSH target and install NixOS? [y/N]")]
install host target:
    nix run .#nixos-anywhere -- --flake ".#$1" --phases kexec,disko,install --target-host "$2"

# Clean install from a NixOS live USB or ISO onto this machine
[confirm("Erase the configured disk on THIS machine, install NixOS, set the login password, and reboot? [y/N]")]
install-local host:
    nix --extra-experimental-features 'nix-command flakes' eval --raw ".#nixosConfigurations.$1.config.system.build.toplevel.drvPath" > /dev/null
    sudo nix --extra-experimental-features 'nix-command flakes' run --inputs-from . disko -- --mode destroy,format,mount --flake ".#$1"
    sudo nixos-install \
        --option extra-substituters https://cache.numtide.com \
        --option extra-trusted-public-keys niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g= \
        --flake ".#$1" --no-root-passwd
    sudo nixos-enter --root /mnt --command 'passwd piotr'
    sudo reboot
