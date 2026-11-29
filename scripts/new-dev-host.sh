#!/usr/bin/env bash
set -euo pipefail

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

(($# == 5 || $# == 6)) ||
	die "Usage: just new-dev-host HOST USER@TARGET PUBLIC_KEY live|kexec encrypted|plain [DISK_BY_ID]"

host=$1
target=$2
key_file=$3
scan_mode=$4
layout=$5
disk=${6:-}
host_dir="modules/hosts/$host"

[[ $host =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
	die "Use a lowercase DNS hostname."
[[ $target =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*@[a-zA-Z0-9_][a-zA-Z0-9_.:-]*$ ]] ||
	die "Use an SSH destination of the form USER@HOST."
[[ ! -e $host_dir && ! -L $host_dir ]] || die "$host_dir already exists."
[[ $scan_mode == live || $scan_mode == kexec ]] || die "Choose live or kexec."
[[ $layout == encrypted || $layout == plain ]] || die "Choose encrypted or plain."

mapfile -t key_lines <"$key_file"
((${#key_lines[@]} == 1)) || die "Supply a file containing one SSH public key."
read -r key_type key_data _ <<<"${key_lines[0]}"
[[ $key_type =~ ^[a-zA-Z0-9@._+-]+$ && $key_data =~ ^[a-zA-Z0-9+/]+={0,2}$ ]] ||
	die "Invalid SSH public key."
ssh-keygen -lf "$key_file" >/dev/null || die "Invalid SSH public key."

if [[ $layout == encrypted ]]; then
	printf '%s\n' 'The encrypted layout needs a console passphrase before SSH starts unless you configure early unlock.'
fi

ssh "$target" '
  set -eu
  if [ "$(id -u)" -ne 0 ]; then sudo -n true; fi
  test "$(uname -m)" = x86_64 || { echo "This template requires x86_64." >&2; exit 1; }
  test -d /sys/firmware/efi || { echo "This template requires UEFI boot." >&2; exit 1; }
  lsblk -o NAME,SIZE,MODEL,SERIAL,TYPE,MOUNTPOINTS
  ls -l /dev/disk/by-id/
'

if [[ -z $disk ]]; then
	read -r -p 'Whole-drive /dev/disk/by-id/ path: ' disk
fi
[[ $disk =~ ^/dev/disk/by-id/[A-Za-z0-9_.:+-]+$ ]] || die "Use a whole-drive /dev/disk/by-id/ path."

printf '%s\n' "$disk" | ssh "$target" '
  set -eu
  IFS= read -r disk
  device=$(readlink -e -- "$disk")
  test -b "$device" && test "$(lsblk -dn -o TYPE -- "$device")" = disk ||
    { echo "The selected path must resolve to a whole disk." >&2; exit 1; }
  lsblk -dn -o PATH,TYPE,SIZE,MODEL,SERIAL,WWN -- "$device"
'

scan_dir=$(mktemp -d /tmp/nixconfig-hardware.XXXXXXXX)
draft=
trap 'rm -rf -- "$scan_dir"; if [[ -n $draft ]]; then rm -rf -- "$draft"; fi' EXIT
hardware="$scan_dir/_hardware-configuration.nix"
install_target=$target

if [[ $scan_mode == kexec ]]; then
	read -r -p "Boot $target into the temporary installer now? This interrupts the running OS. [y/N] " answer
	[[ $answer == y || $answer == yes ]] || die "Cancelled."
	nix run .#nixos-anywhere -- --flake ".#$host" --target-host "$target" \
		--phases kexec --generate-hardware-config nixos-generate-config "$hardware"
	install_target="root@${target#*@}"
else
	ssh "$target" '
    if [ "$(id -u)" -ne 0 ]; then set -- sudo -n; else set --; fi
    exec "$@" nixos-generate-config --show-hardware-config --no-filesystems
  ' >"$hardware"
fi
[[ -s $hardware ]] || die "Hardware scan returned an empty file."

draft=$(mktemp -d .new-dev-host.XXXXXXXX)
cp -- "$hardware" "$draft/_hardware-configuration.nix"
cat >"$draft/default.nix" <<NIX
{ self, inputs, ... }:
let
  hostName = builtins.baseNameOf (toString ./.);
in
{
  flake.nixosConfigurations.\${hostName} = inputs.nixpkgs.lib.nixosSystem {
    modules = with self.modules.nixos; [
      common
      basePackages
      piotr
      inputs.disko.nixosModules.disko
      ./_disk.nix
      ./_hardware-configuration.nix
      {
        networking.hostName = hostName;
        networking.useDHCP = true;
        system.stateVersion = "26.05";

        boot.loader.systemd-boot.enable = true;
        boot.loader.efi.canTouchEfiVariables = true;
        disko.devices.disk.main.device = "$disk";

        users.users.piotr.openssh.authorizedKeys.keys = [
          "$key_type $key_data"
        ];
        services.openssh = {
          enable = true;
          settings = {
            PasswordAuthentication = false;
            KbdInteractiveAuthentication = false;
            PermitRootLogin = "no";
          };
        };
      }
    ];
  };
}
NIX

if [[ $layout == encrypted ]]; then
	cat >"$draft/_disk.nix" <<NIX
{
  imports = [ ../_encrypted-disk.nix ];

  disko.devices.disk.main.content.partitions.system.content.name = "$host-crypt";
}
NIX
else
	cat >"$draft/_disk.nix" <<'NIX'
{
  imports = [ ../_plain-disk.nix ];
}
NIX
fi

chmod 755 "$draft"
mv -T --no-clobber -- "$draft" "$host_dir"
[[ ! -d $draft ]] || die "$host_dir already exists."

for file in "$host_dir"/*.nix; do
	git diff --no-index -- /dev/null "$file" || [[ $? == 1 ]]
done
printf '\nReview and stage %s. Verify the disk and SSH access on %s before installing.\n' "$host_dir" "$install_target"
printf 'See docs/install.md for verification and first boot. Install with: just install %s %s\n' "$host" "$install_target"
