{ self, ... }:
let
  installTest =
    host: layout:
    (host.extendModules {
      modules = [
        layout
        ({ lib, ... }: {
          swapDevices = lib.mkForce [
            {
              device = "/swapfile";
              size = 256;
            }
          ];
          disko.tests = {
            # Keep the VM test instrumentation's log level for workstation hosts.
            extraConfig.boot.consoleLogLevel = lib.mkForce 7;
            extraConfig.specialisation.updated.configuration.environment.etc."install-test-generation".text =
              "updated";
            extraChecks = ''
              machine.wait_for_unit("multi-user.target")
              machine.succeed("mountpoint /boot && swapon --show=NAME --noheadings | grep .")
              machine.succeed("touch /root/installation-persisted")
              # The VM shares a read-only 9p store. Nix needs to set its directory ownership.
              machine.succeed("mkdir -p /root/store-upper /root/store-work")
              machine.succeed("mount -t overlay overlay -o lowerdir=/nix/store,upperdir=/root/store-upper,workdir=/root/store-work /nix/store")
              # Import the installation closure into the booted guest's empty Nix database.
              machine.succeed("registration=$(grep -lFx \"$(readlink -f /run/current-system)\" /nix/store/*-closure-info/registration | head -n1) && nix-store --load-db < \"$registration\"")
              machine.succeed("nixos-rebuild switch --store-path $(readlink -f /run/current-system/specialisation/updated)")
              machine.succeed("grep -Fx updated /etc/install-test-generation && test -f /root/installation-persisted")
            '';
          };
        })
      ];
    }).config.system.build.installTest;
in
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      ...
    }:
    let
      encrypted =
        host:
        let
          mapper = host.config.disko.devices.disk.main.content.partitions.system.content.name;
        in
        {
          disko = {
            # The disko test installer creates this fixture on its temporary root.
            devices.disk.main.content.partitions.system.content.passwordFile = "/tmp/secret.key";
            tests = {
              enableOCR = true;
              bootCommands = ''
                machine.wait_for_text("[Pp]assphrase")
                machine.send_chars("secretsecret\n")
              '';
              extraChecks = lib.mkAfter ''
                machine.succeed("cryptsetup status ${mapper} | grep -iw LUKS2")
                machine.succeed("test $(findmnt -no MAJ:MIN /) = $(lsblk -dnro MAJ:MIN /dev/mapper/${mapper})")
                machine.succeed("test $(swapon --noheadings --show=NAME) = /swapfile && test $(findmnt -no TARGET -T /swapfile) = /")
              '';
            };
          };
        };
      testLayouts = {
        luks = encrypted;
        filesystem = _: { };
      };
      hosts = lib.filterAttrs (
        _: host: host.pkgs.stdenv.hostPlatform.system == system
      ) self.nixosConfigurations;
      testForHost =
        name: host:
        let
          partitionType = host.config.disko.devices.disk.main.content.partitions.system.content.type or "";
          layout =
            testLayouts.${partitionType}
              or (throw "Choose an install test layout for ${name} in modules/install.nix");
        in
        lib.nameValuePair "${name}-install" (installTest host (layout host));
    in
    {
      packages.nixos-anywhere = pkgs.nixos-anywhere;
      checks = lib.mapAttrs' testForHost hosts;
    };
}
