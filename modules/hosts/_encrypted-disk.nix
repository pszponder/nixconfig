{
  imports = [ ./_uefi-disk.nix ];

  disko.devices.disk.main.content.partitions.system = {
    type = "8309";
    size = "100%";
    content = {
      type = "luks";
      extraFormatArgs = [
        "--type"
        "luks2"
      ];
      content = {
        type = "filesystem";
        format = "ext4";
        mountpoint = "/";
      };
    };
  };
}
