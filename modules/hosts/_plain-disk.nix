{
  imports = [ ./_uefi-disk.nix ];

  disko.devices.disk.main.content.partitions.system = {
    type = "8300";
    size = "100%";
    content = {
      type = "filesystem";
      format = "ext4";
      mountpoint = "/";
    };
  };
}
