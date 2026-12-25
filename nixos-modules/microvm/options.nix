{ config, lib, pkgs, ... }:
let
  self-lib = import ../../lib {
    inherit lib;
  };

  cfg = config.microvm;
  hostName = config.networking.hostName or "$HOSTNAME";
  kernelAtLeast = lib.versionAtLeast config.boot.kernelPackages.kernel.version;
in
{
  options.microvm = with lib; {
    guest.enable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to enable the microvm.nix guest module at all.
      '';
    };

    optimize.enable = lib.mkOption {
      description = ''
        Enables some optimizations by default to closure size and startup time:
          - defaults documentation to off
          - defaults to using systemd in initrd
          - use systemd-networkd
          - disables systemd-network-wait-online
          - disables NixOS system switching if the host store is not mounted

        This takes a few hundred MB off the closure size, including qemu,
        allowing for putting MicroVMs inside Docker containers.
      '';

      type = lib.types.bool;
      default = true;
    };

    cpu = mkOption {
      type = with types; nullOr str;
      default = null;
      description = ''
        What CPU to emulate, if any. If different from the host
        architecture, it will have a serious performance hit.

        ::: {.note}
        Only supported with qemu.
        :::
      '';
    };

    hypervisor = mkOption {
      type = types.enum self-lib.hypervisors;
      default = "qemu";
      description = ''
        Which hypervisor to use for this MicroVM

        Choose one of: ${lib.concatStringsSep ", " self-lib.hypervisors}
      '';
    };

    preStart = mkOption {
      description = "Commands to run before starting the hypervisor";
      default = "";
      type = types.lines;
    };

    extraArgsScript = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = ''
        A script to provide additional arguments for the hypervisor at runtime.

        The script must output a single line with arguments for the hypervisor.
      '';
    };

    socket = mkOption {
      description = "Hypervisor control socket path";
      default = "${hostName}.sock";
      defaultText = literalExpression ''"''${hostName}.sock"'';
      type = with types; nullOr str;
    };

    user = mkOption {
      description = "User to switch to when started as root";
      default = null;
      type = with types; nullOr str;
    };

    kernel = mkOption {
      description = "Kernel package to use for MicroVM runners. Better set `boot.kernelPackages` instead.";
      default = config.boot.kernelPackages.kernel;
      defaultText = literalExpression ''"''${config.boot.kernelPackages.kernel}"'';
      type = types.package;
    };

    initrdPath = mkOption {
      description = "Path to the initrd file in the initrd package";
      default = "${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile}";
      defaultText = literalExpression ''"''${config.system.build.initialRamdisk}/''${config.system.boot.loader.initrdFile}"'';
      type = types.path;
    };

    vcpu = mkOption {
      description = "Number of virtual CPU cores";
      default = 1;
      type = types.ints.positive;
    };

    mem = mkOption {
      description = "Amount of RAM in megabytes";
      default = 512;
      type = types.ints.positive;
    };

    hugepageMem = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether to use hugepages as memory backend.
        Supported by cloud-hypervisor and crosvm. On crosvm this only advises
        the host kernel to use transparent hugepages; it does not reserve
        hugepages or guarantee runtime usage of hugepages.
      '';
    };

    hotplugMem = mkOption {
      description = ''
        Amount of hotplug memory in megabytes.

        This describes the maximum amount of memory that can be dynamically added to the VM with virtio-mem.
      '';
      default = 0;
      type = types.ints.unsigned;
    };

    hotpluggedMem = mkOption {
      description = ''
        Amount of hotplugged memory in megabytes.

        This basically describes the amount of hotplug memory the VM starts with.
      '';
      default = config.microvm.hotplugMem;
      type = types.ints.unsigned;
    };

    balloon = mkOption {
      description = ''
        Whether to enable ballooning.

        By "inflating" or increasing the balloon the host can reduce the VMs
        memory amount and reclaim it for itself.
        When "deflating" or decreasing the balloon the host can give the memory
        back to the VM.

        On QEMU, cloud-hypervisor and crosvm this also enables free page
        reporting, so the guest hands memory it isn't using back to the host
        even if the balloon is never inflated.

        virtio-mem (see `hotplugMem`) is the better way to resize guest memory
        where the hypervisor supports it (cloud-hypervisor, and QEMU with a
        machine type other than `microvm`), but it doesn't replace free page
        reporting, so the two are useful together.
      '';
      default = false;
      type = types.bool;
    };

    initialBalloonMem = mkOption {
      description = ''
        Amount of initial balloon memory in megabytes.
      '';
      default = 0;
      type = types.ints.unsigned;
    };

    deflateOnOOM = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to enable automatic balloon deflation on out-of-memory.
      '';
    };


    forwardPorts = mkOption {
      type = types.listOf
        (types.submodule {
          options.from = mkOption {
            type = types.enum [ "host" "guest" ];
            default = "host";
            description =
              ''
                Controls the direction in which the ports are mapped:

                - <literal>"host"</literal> means traffic from the host ports
                is forwarded to the given guest port.

                - <literal>"guest"</literal> means traffic from the guest ports
                is forwarded to the given host port.
              '';
          };
          options.proto = mkOption {
            type = types.enum [ "tcp" "udp" ];
            default = "tcp";
            description = "The protocol to forward.";
          };
          options.host.address = mkOption {
            type = types.str;
            default = "";
            description = "The IPv4 address of the host.";
          };
          options.host.port = mkOption {
            type = types.port;
            description = "The host port to be mapped.";
          };
          options.guest.address = mkOption {
            type = types.str;
            default = "";
            description = "The IPv4 address on the guest VLAN.";
          };
          options.guest.port = mkOption {
            type = types.port;
            description = "The guest port to be mapped.";
          };
        });
      default = [];
      example = lib.literalExpression /* nix */ ''
        [ # forward local port 2222 -> 22, to ssh into the VM
          { from = "host"; host.port = 2222; guest.port = 22; }

          # forward local port 80 -> 10.0.2.10:80 in the VLAN
          { from = "guest";
            guest.address = "10.0.2.10"; guest.port = 80;
            host.address = "127.0.0.1"; host.port = 80;
          }
        ]
      '';
      description =
        ''
          When using the SLiRP user networking (default), this option allows to
          forward ports to/from the host/guest.

          ::: {.warning}
          If the NixOS firewall on the virtual machine is enabled, you
          also have to open the guest ports to enable the traffic
          between host and guest.
          :::

          ::: {.note}
          Currently QEMU supports only IPv4 forwarding.
          :::
        '';
    };

    volumes = mkOption {
      description = "Disk images";
      default = [];
      type = with types; listOf (submodule {
        options = {
          image = mkOption {
            type = str;
            description = "Path to disk image on the host";
          };
          serial = mkOption {
            type = nullOr str;
            default = null;
            description = "User-configured serial number for the disk";
          };
          direct = mkOption {
            type = bool;
            default = false;
            description = "Whether to set O_DIRECT on the disk.";
          };
          readOnly = mkOption {
            type = bool;
            default = false;
            description = "Turn off write access";
          };
          label = mkOption {
            type = nullOr str;
            default = null;
            description = "Label of the volume, if any. Only applicable if `autoCreate` is true; otherwise labeling of the volume must be done manually";
          };
          mountPoint = mkOption {
            type = nullOr path;
            description = "If and where to mount the volume inside the container";
          };
          size = mkOption {
            type = int;
            description = "Volume size (in MiB) if created automatically";
          };
          autoCreate = mkOption {
            type = bool;
            default = true;
            description = "Created image on host automatically before start?";
          };
          mkfsExtraArgs = mkOption {
            type = listOf str;
            default = [];
            description = "Set extra Filesystem creation parameters";
          };
          fsType = mkOption {
            type = str;
            default = "ext4";
            description = "Filesystem for automatic creation and mounting";
          };
          imageType = mkOption {
            type = types.enum [ "raw" "qcow2" "vhd" "vhdx" ];
            default = "raw";
            description = ''
              Format of the image (only passed to the hypervisor, does not change format of the image created if `autoCreate` is true).

              ::: {.note}
              Only supported with cloud-hypervisor.
              :::
            '';
          };
        };
      });
    };

    interfaces = mkOption {
      description = "Network interfaces";
      default = [];
      type = with types; listOf (submodule {
        options = {
          type = mkOption {
            type = enum [ "user" "tap" "macvtap" "bridge" ];
            description = ''
              Interface type
            '';
          };
          id = mkOption {
            type = str;
            description = ''
              Interface name on the host
            '';
          };
          macvtap.link = mkOption {
            type = str;
            description = ''
              Attach network interface to host interface for type = "macvlan"
            '';
          };
          macvtap.mode = mkOption {
            type = enum ["private" "vepa" "bridge" "passthru" "source"];
            description = ''
              The MACVLAN mode to use
            '';
          };
          bridge = mkOption {
            type = nullOr str;
            default = null;
            description = ''
              Attach network interface to host bridge interface for type = "bridge"
            '';
          };
          mac = mkOption {
            type = str;
            description = ''
              MAC address of the guest's network interface
            '';
          };
          tap.vhost = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Enable vhost-net for TAP interfaces.

              When enabled, packet processing is offloaded to the kernel's
              vhost-net module instead of hypervisor userspace, significantly
              improving network throughput (~10 Gbps vs ~1.5 Gbps).

              Supported by QEMU and crosvm. Requires the vhost_net kernel
              module and access to /dev/vhost-net on the host.
            '';
          };
          offload = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Enable the checksum and segmentation offloads
              (`offload_csum`, `offload_tso`, `offload_ufo`) on the
              cloud-hypervisor network device.

              When false, cloud-hypervisor's default applies: on up to
              v53, off since v54 because of CVE-2026-99999. Only enable
              them on a host kernel with the fix for it.
            '';
          };
        };
      });
    };

    shares = mkOption {
      description = "Shared directory trees";
      default = [];
      type = with types; listOf (submodule ({ config, ... }: {
        options = {
          tag = mkOption {
            type = str;
            description = "Unique virtiofs daemon tag";
          };
          socket = mkOption {
            type = nullOr str;
            default =
              if config.proto == "virtiofs" && !(config.dax && cfg.hypervisor == "crosvm")
              then "${hostName}-virtiofs-${config.tag}.sock"
              else null;
            description = ''
              Socket for communication with virtiofs daemon.

              `null` for a DAX share on crosvm, which runs no virtiofsd.
            '';
          };
          source = mkOption {
            type = nonEmptyStr;
            description = "Path to shared directory tree";
          };
          securityModel = mkOption {
            type = enum [ "passthrough" "none" "mapped" "mapped-file" ];
            default = "none";
            description = "What security model to use for the shared directory";
          };
          mountPoint = mkOption {
            type = path;
            description = "Where to mount the share inside the container";
          };
          proto = mkOption {
            type = enum [ "9p" "virtiofs" ];
            description = "Protocol for this share";
            default = "9p";
          };
          readOnly = mkOption {
            type = bool;
            description = "Turn off write access";
            default = false;
          };
          cache = mkOption {
            type = enum [ "auto" "always" "metadata" "never" ];
            description = "Virtiofs caching policy for the file system, ignored when 9p is used";
            default = "auto";
          };
          posixAcl = mkOption {
            type = bool;
            default = true;
            description = ''
              Pass `--posix-acl --xattr` to virtiofsd. Disable when using
              `--translate-uid`/`--translate-gid` (asserted to be mutually exclusive
              with `--posix-acl`, see asserts.nix).
            '';
          };
          extraArgs = mkOption {
            type = listOf str;
            default = [];
            description = "Extra arguments passed to virtiofsd for this share.";
          };
          dax = mkOption {
            type = bool;
            default = false;
            description = ''
              Enable DAX for this virtiofs share, letting the guest map file
              contents directly from the host's page cache. Ignored unless
              `proto` is `"virtiofs"`.

              Only `alioth` and `crosvm` support this. virtiofsd cannot do
              DAX, so on crosvm the share is served by crosvm's own built-in
              virtio-fs device instead: it gets no `socket`, ignores
              `extraArgs`, and cannot be `readOnly`.
            '';
          };
          daxWindowSize = mkOption {
            type = types.ints.positive;
            default = 8192;
            example = 4096;
            description = ''
              Size of the DAX window in megabytes, used when `dax = true`.

              Only `alioth` honors this. The default matches the 8GiB
              window that crosvm hard-codes.
            '';
          };
        };
      }));
    };

    devices = mkOption {
      description = "PCI/platform/USB devices that are passed from the host to the MicroVM";
      default = [];
      example = literalExpression /* nix */ ''
        [ {
          bus = "pci";
          path = "0000:01:00.0";
        } {
          bus = "pci";
          path = "0000:01:01.0";
          deviceExtraArgs = "id=hostId,x-igd-opregion=on";
        } {
          # QEMU only
          bus = "usb";
          path = "vendorid=0xabcd,productid=0x0123";
        } ]
      '';
      type = with types; listOf (submodule ({ config, ... }: {
        options = {
          bus = mkOption {
            type = enum [ "pci" "platform" "usb" ];
            description = ''
              Bus that identifies the host device.
            '';
          };
          path = mkOption {
            type = str;
            description = ''
              Identification of the device on its bus
            '';
          };
          qemu = {
            id = mkOption {
              type = nullOr str;
              default = null;
              description = ''
                QEMU device identifier (optional)
              '';
            };
            bus = mkOption {
              type = nullOr str;
              default = null;
              description = ''
                QEMU bus to which this device is attached (optional)
              '';
            };
            deviceExtraArgs = mkOption {
              type =  nullOr str;
              default = null;
              description = ''
                Device additional arguments (optional)
              '';
            };
          };
          crosvm = {
            dtSymbol = mkOption {
              type = nullOr str;
              default = null;
              description = "Device-tree symbol assigned to this device.";
            };
            guestAddress = mkOption {
              type = nullOr str;
              default = null;
              description = "PCI address assigned to this device in the guest.";
            };
            iommu = mkOption {
              type = enum [ "off" "viommu" "coiommu" ];
              default = if config.bus == "platform" then "off" else "viommu";
              defaultText = literalExpression ''if config.bus == "platform" then "off" else "viommu"'';
              description = "Crosvm IOMMU mode for this device.";
            };
            mmioBase = mkOption {
              type = nullOr ints.unsigned;
              default = null;
              description = ''
                Exact guest physical address for a single-region Crosvm platform device.
                Requires a Crosvm build with the Ghaf `mmio-base` extension.
              '';
            };
            mapEarly = mkOption {
              type = bool;
              default = false;
              description = ''
                Map this Crosvm platform device before guest execution starts.
                Requires a Crosvm build with the Ghaf `map-early` extension.
              '';
            };
          };
        };
      }));
    };

    vsock.cid = mkOption {
      default = null;
      type = with types; nullOr int;
      description = ''
        Virtual Machine address;
        setting it enables AF_VSOCK

        The following are reserved:
        - 0: Hypervisor
        - 1: Loopback
        - 2: Host
      '';
    };

    vsock.warnOnMissingCid = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Warn that cloud-hypervisor cannot pass systemd-notify
        without a vsock CID. Set to `false` for a guest that has
        no vsock on purpose.
      '';
    };

    registerWithMachined = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Register this MicroVM with systemd-machined on the host, enabling management via machinectl.

        When enabled, a registration script is generated in the runner package. The host module will call this
        script after the hypervisor starts. The VM is registered with class "vm" using the UUID from `machineId`
        (or a deterministic UUID derived from hostname).

        Supported machinectl commands:
        - `list`, `status`, `show` - VM visibility
        - `terminate`, `kill` - stop VM (will auto-restart if Restart=always)

        Note: `machinectl reboot` stops the VM but won't auto-restart it because systemd treats it as an
        intentional stop. Use `systemctl restart microvm@<name>` for restarts.
      '';
    };

    machineId = mkOption {
      type = with types; nullOr str;
      default =
        let
          hash = builtins.hashString "sha256" "microvm.nix:${hostName}";
          hs = offset: len:
            builtins.substring offset len hash;
        in builtins.concatStringsSep "-" [
          (hs 0 8)
          (hs 8 4)
          (hs 12 4)
          (hs 16 4)
          (hs 20 12)
        ];
      example = "a67472e5-570e-5c8a-b18c-ae3c77701050";
      description = ''
        UUID for this MicroVM, used for:
        - Registration with systemd-machined
        - SMBIOS system UUID (QEMU only)
        - Guest /etc/machine-id initialization when explicitly set

        If null, a deterministic UUIDv5 is generated at runtime from the hostname
        for machined registration and SMBIOS UUID.

        Format: 8-4-4-4-12 hex digits (standard UUID format).
      '';
    };

    kernelParams = mkOption {
      type = with types; listOf str;
      description = "Includes boot.kernelParams but doesn't end up in toplevel, thereby allowing references to toplevel";
    };

    storeOnDisk = mkOption {
      type = types.bool;
      default = ! lib.any ({ source, ... }:
        source == "/nix/store"
      ) config.microvm.shares;
      description = "Whether to boot with the storeDisk, that is, unless the host's /nix/store is a microvm.share.";
    };

    registerClosure = lib.mkEnableOption ''
      Register system closure's store paths in Nix db.

      While enabled by default, this option may be incompatible with a persistent writable store overlay.
    '' // {
      default = config.microvm.guest.enable;
    };

    writableStoreOverlay = mkOption {
      type = with types; nullOr str;
      default = null;
      example = "/nix/.rw-store";
      description = ''
        Path to the writable /nix/store overlay.

        If set to a filesystem path, the initrd will mount /nix/store
        as an overlay filesystem consisting of the read-only part as a
        host share or from the built storeDisk, and this configuration
        option as the writable overlay part. This allows you to build
        nix derivations *inside* the VM.

        Make sure that the path points to a writable filesystem
        (tmpfs, volume, or share).
      '';
    };

    graphics = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Enable GUI support.

          The graphics backend is chosen by `microvm.graphics.backend`.
          The `gtk` and `cocoa` backends are intended for the interactive
          use-case and cannot be started through systemd jobs.
          The `headless` backend can be started through a systemd job
          as it does not open a host window.
        '';
      };

      crosvmPackage = mkOption {
        description = "crosvm package to use when running graphics (for cloud-hypervisor and crosvm)";
        default = pkgs.crosvm;
        defaultText = literalExpression ''"''${pkgs.crosvm}"'';
        type = types.package;
      };

      backend = mkOption {
        type = types.enum [ "gtk" "cocoa" "headless" ];
        default = if pkgs.stdenv.hostPlatform.isDarwin then "cocoa" else "gtk";
        defaultText = lib.literalExpression ''if pkgs.stdenv.hostPlatform.isDarwin then "cocoa" else "gtk"'';
        description = ''
          QEMU display backend to use when `graphics.enable` is true.

          Defaults to `cocoa` on Darwin hosts and `gtk` otherwise.
        '';
      };

      socket = mkOption {
        type = types.str;
        default = "${hostName}-gpu.sock";
        description = ''
          Path of vhost-user socket
        '';
      };

      vulkan = mkOption {
        type = with types; nullOr (enum [ "venus" "drm_native_context" ]);
        default = null;
        description = ''
          QEMU Vulkan translation protocol to use for enabling virtio-gpu Vulkan support.
        '';
      };

      hostmem = mkOption {
        type = types.str;
        default = "256M";
        description = ''
          Size of the QEMU virtio-gpu host memory window, typically between 256M and 8G.
          The value must include a unit suffix (M or G).
        '';
      };
    };

    vmHostPackages = mkOption {
      description = "If set, overrides the default host package.";
      example = "nixpkgs.legacyPackages.aarch64-darwin.pkgs";
      type = types.pkgs;
      default = if cfg.cpu == null then pkgs else pkgs.buildPackages;
      defaultText = lib.literalExpression "if config.microvm.cpu == null then pkgs else pkgs.buildPackages";
    };

    qemu.machine = mkOption {
      type = types.str;
      description = ''
        QEMU machine model, eg. `microvm`, or `q35`

        Get a full list with `qemu-system-x86_64 -M help`

        This has a default declared with `lib.mkDefault` because it
        depends on ''${pkgs.system}.
      '';
    };

    qemu.machineOpts = mkOption {
      type = with types; nullOr (attrsOf str);
      default = null;
      description = "Overwrite the default machine model options.";
    };

    qemu.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Extra arguments to pass to qemu.";
    };

    qemu.serialConsole = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether to enable the virtual serial console on qemu.
      '';
    };

    qemu.pcieRootPorts = mkOption {
      description = ''
        A list of PCIe root ports that can be used for hot-plugging PCIe devices.
        This is particularly useful on the Q35 machine type, which does not support
        hot-plugging on the base PCIe root bus (pcie.0). Creating root ports allows
        attaching and detaching PCIe devices at runtime and can also be useful for
        devices that require their own dedicated PCIe slot with a fixed address, etc.
        For additional details see the QEMU PCI Express Guidelines:
        <https://gitlab.com/qemu-project/qemu/-/blob/master/docs/pcie.txt>
      '';
      default = [];
      example = literalExpression /* nix */ ''
        [ {
          bus = "pcie.0";
          id = "pci_port_0";
          chassis = 0;
        } ]
      '';
      type = with types; listOf (submodule {
        options = {
          id = mkOption {
            type = str;
            description = ''
              A unique identifier for this PCIe root port.
            '';
          };
          bus = mkOption {
            type = nullOr str;
            default = null;
            description = ''
              The PCIe bus on which the root port will be created.
            '';
          };
          chassis = mkOption {
            type = nullOr int;
            default = null;
            description = ''
              The chassis number associated with this PCIe root port.
            '';
          };
          slot = mkOption {
            type = nullOr str;
            default = null;
            description = ''
              PCIe slot number.
            '';
          };
          addr = mkOption {
            type = nullOr str;
            default = null;
            description = ''
              PCIe address on the parent bus.
            '';
          };
        };
      });
    };

    qemu.package = mkOption {
      description = "The QEMU package to use.";
      type = types.package;
      default = if cfg.cpu == null && cfg.vmHostPackages.stdenv.hostPlatform.isLinux then
        # If no CPU is requested and the host is Linux, use qemu with KVM support (hardware-accelerated)
        cfg.vmHostPackages.qemu_kvm
      else
        # Different CPU architectures like darwin or Non-Linux use the generic qemu package
        cfg.vmHostPackages.qemu;
      defaultText = lib.literalExpression ''
        if config.microvm.cpu == null && config.microvm.vmHostPackages.stdenv.hostPlatform.isLinux then
          # If no CPU is requested and the host is Linux, use qemu with KVM support (hardware-accelerated)
          config.microvm.vmHostPackages.qemu_kvm
        else
          # Different CPU architectures like darwin or Non-Linux use the generic qemu package
          config.microvm.vmHostPackages.qemu
      '';
    };

    alioth.package = mkOption {
      description = "The alioth package to use.";
      type = types.package;
      default = cfg.vmHostPackages.alioth;
      defaultText = lib.literalExpression "config.microvm.vmHostPackages.alioth";
    };

    cloud-hypervisor.platformOEMStrings = mkOption {
      type = with types; listOf str;
      default = [];
      description = ''
        Extra arguments to pass to cloud-hypervisor's --platform oem_strings=[] argument.

        All the oem strings will be concatenated with a comma (,) and wrapped in oem_string=[].

        Do not include oem_string= or the [] brackets in the value.

        The resulting string will be combined with any --platform options in
        `config.microvm.cloud-hypervisor.extraArgs` and passed as a single
        --platform option to cloud-hypervisor
      '';
      example = lib.literalExpression /* nix */ ''[ "io.systemd.credential:APIKEY=supersecret" ]'';
    };

    cloud-hypervisor.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Extra arguments to pass to cloud-hypervisor.";
    };

    cloud-hypervisor.package = mkOption {
      description = "The cloud-hypervisor package to use.";
      type = types.package;
      default = if cfg.graphics.enable then
        cfg.vmHostPackages.cloud-hypervisor-graphics
      else
        cfg.vmHostPackages.cloud-hypervisor;
      defaultText = lib.literalExpression ''
        if config.microvm.graphics.enable then
          config.microvm.vmHostPackages.cloud-hypervisor-graphics
        else
          config.microvm.vmHostPackages.cloud-hypervisor
      '';
    };

    crosvm.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Extra arguments to pass to crosvm.";
    };

    crosvm.deviceTreeOverlays = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Device-tree overlay filenames passed to Crosvm.";
    };

    crosvm.memoryBase = mkOption {
      type = with types; nullOr ints.unsigned;
      default = null;
      description = ''
        Base guest physical address of Crosvm RAM.
        Requires a Crosvm build with the Ghaf `--mem base` extension.
      '';
    };

    crosvm.platformMmio = mkOption {
      type = with types; nullOr (submodule {
        options = {
          base = mkOption {
            type = ints.unsigned;
            description = "Base guest physical address of the Crosvm platform MMIO aperture.";
          };
          size = mkOption {
            type = ints.positive;
            description = "Size in bytes of the Crosvm platform MMIO aperture.";
          };
        };
      });
      default = null;
      description = ''
        Explicit Crosvm platform MMIO aperture.
        Requires a Crosvm build with the Ghaf `--platform-mmio` extension.
      '';
    };

    crosvm.pivotRoot = mkOption {
      type = with types; nullOr str;
      default = null;
      description = "A Hypervisor's sandbox directory";
    };

    crosvm.package = mkOption {
      description = "The crosvm package to use.";
      type = types.package;
      default = cfg.vmHostPackages.crosvm;
      defaultText = lib.literalExpression "config.microvm.vmHostPackages.crosvm";
    };

    firecracker.cpu = mkOption {
      type = with types; nullOr attrs;
      default = null;
      description = "Custom CPU template passed to firecracker.";
    };

    firecracker.driveIoEngine = mkOption {
      type = types.enum [ "Async" "Sync" ];
      default = "Async";
      description = "Type of IO engine to use for Firecracker drives (disks).";
    };

    firecracker.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Extra arguments to pass to firecracker.";
    };

    firecracker.extraConfig = mkOption {
      type = types.submodule {
        freeformType =
          # vendored (pkgs.formats.json {}).type to avoid pkgs dependency and eval failure in search's
          with types;
          let
            baseType = oneOf [
              bool
              int
              float
              str
              path
              (attrsOf valueType)
              (listOf valueType)
            ];
            valueType = nullOr baseType // {
              description = "JSON value";
            };
          in
          valueType;
      };
      default = {};
      description = "Extra config to merge into Firecracker JSON configuration";
    };

    firecracker.package = mkOption {
      description = "The firecracker package to use.";
      type = types.package;
      default = cfg.vmHostPackages.firecracker;
      defaultText = lib.literalExpression "config.microvm.vmHostPackages.firecracker";
    };

    kvmtool.package = mkOption {
      description = "The kvmtool package to use.";
      type = types.package;
      default = cfg.vmHostPackages.kvmtool;
      defaultText = lib.literalExpression "config.microvm.vmHostPackages.kvmtool";
    };

    stratovirt.package = mkOption {
      description = "The stratovirt package to use.";
      type = types.package;
      default = if cfg.guest.enable && cfg.optimize.enable then
        # Keep gtk3 out of the runner closure. Overriding here instead of
        # in a nixpkgs overlay avoids re-instantiating nixpkgs for every MicroVM.
        cfg.vmHostPackages.stratovirt.override { gtk3 = null; }
      else
        cfg.vmHostPackages.stratovirt;
      defaultText = lib.literalExpression ''
        if config.microvm.guest.enable && config.microvm.optimize.enable then
          config.microvm.vmHostPackages.stratovirt.override { gtk3 = null; }
        else
          config.microvm.vmHostPackages.stratovirt
      '';
    };

    vfkit.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = "Extra arguments to pass to vfkit.";
    };

    vfkit.logLevel = mkOption {
      type = with types; nullOr (enum ["debug" "info" "error"]);
      default = "info";
      description = "vfkit log level.";
    };

    vfkit.package = mkOption {
      description = "The vfkit package to use.";
      type = types.package;
      default = cfg.vmHostPackages.vfkit;
      defaultText = lib.literalExpression "config.microvm.vmHostPackages.vfkit";
    };

    vfkit.rosetta = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Enable Rosetta support for running x86_64 binaries in ARM64 Linux VMs.
          Only works on Apple Silicon (ARM) Macs.

          When enabled, the Rosetta virtiofs share will be automatically mounted
          and binfmt will be configured to use Rosetta for x86_64 binaries.
        '';
      };

      install = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Automatically install Rosetta if missing.
          If false and Rosetta is not installed, vfkit will fail to start.
        '';
      };

      ignoreIfMissing = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Continue execution even if Rosetta installation fails or is unavailable.
          Useful for configurations that should work on both ARM and Intel Macs.
        '';
      };
    };

    prettyProcnames = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Set a recognizable process name right before executing the Hyperisor.
      '';
    };

    virtiofsd.inodeFileHandles = mkOption {
      type = with types; nullOr (enum [
        "never" "prefer" "mandatory"
      ]);
      default = "prefer";
      description = ''
        When to use file handles to reference inodes instead of O_PATH file descriptors
        (never, prefer, mandatory)

        Allows you to overwrite default behavior in case you hit "too
        many open files" on eg. ZFS.
        <https://gitlab.com/virtio-fs/virtiofsd/-/issues/121>
      '';
    };

    virtiofsd.threadPoolSize = mkOption {
      type = with types; oneOf [ str ints.unsigned ];
      default = "`nproc`";
      description = ''
        The amounts of threads virtiofsd should spawn. This option also takes the special
        string `\`nproc\`` which spawns as many threads as the host has cores.
      '';
    };

    virtiofsd.group = mkOption {
      type = with types; nullOr str;
      default = "kvm";
      description = ''
        The name of the group that will own the Unix domain socket file that virtiofsd creates for communication with the hypervisor.
        If null, the socket will have group ownership of the user running the hypervisor.
      '';
    };

    virtiofsd.extraArgs = mkOption {
      type = with types; listOf str;
      default = [];
      description = ''
        Extra command-line switch to pass to virtiofsd.
      '';
    };

    virtiofsd.warnOnIgnoredExtraArgs = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Warn about `extraArgs` that have no effect because a `dax = true`
        share on crosvm runs no virtiofsd (see `microvm.shares.*.dax`).
      '';
    };

    virtiofsd.package = mkOption {
      description = "The virtiofsd package to use.";
      type = types.package;
      default = cfg.vmHostPackages.virtiofsd;
      defaultText = literalExpression ''config.microvm.vmHostPackages.virtiofsd'';
    };

    runner = mkOption {
      description = "Generated Hypervisor runner for this NixOS";
      type = with types; attrsOf package;
    };

    declaredRunner = mkOption {
      description = "Generated Hypervisor declared by `config.microvm.hypervisor`";
      type = types.package;
      default = config.microvm.runner.${config.microvm.hypervisor};
      defaultText = literalExpression ''"config.microvm.runner.''${config.microvm.hypervisor}"'';
    };

    binScripts = mkOption {
      description = ''
        Script snippets that end up in the runner package's bin/ directory
      '';
      default = {};
      type = with types; attrsOf lines;
    };

    storeDiskType = mkOption {
      type = types.enum [ "squashfs" "erofs" ];
      description = ''
        Boot disk file system type: squashfs is smaller, erofs is supposed to be faster.

        Defaults to erofs, unless the NixOS hardened profile is detected.
      '';
    };

    storeDiskErofsFlags = mkOption {
      type = with types; listOf str;
      description = ''
        Flags to pass to mkfs.erofs

        `"-Ededupe"` is omitted by default because it forces single-threaded, slower builds.
        Add it back if you prefer smaller images over fast, multi-threaded builds.
      '';
      default =
        [ "-zlz4hc" ]
        ++
        lib.optional (kernelAtLeast "5.16") "-Eztailpacking"
        ++
        lib.optional (kernelAtLeast "6.1") "-Efragments";
      defaultText = lib.literalExpression ''
        [ "-zlz4hc" ]
          ++ lib.optional (kernelAtLeast "5.16") "-Eztailpacking"
          ++ lib.optional (kernelAtLeast "6.1") "-Efragments"
        '';
    };

    storeDiskSquashfsFlags = mkOption {
      type = with types; listOf str;
      description = "Flags to pass to gensquashfs";
      default = [ "-c" "zstd" "-j" "$NIX_BUILD_CORES" ];
    };

    storeDiskDirect = mkOption {
      type = types.bool;
      default = builtins.elem config.microvm.hypervisor self-lib.hypervisorsWithStoreDiskDirect;
      defaultText = lib.literalExpression ''builtins.elem config.microvm.hypervisor ${lib.generators.toPretty { multiline = false; } self-lib.hypervisorsWithStoreDiskDirect}'';
      description = ''
        Whether to open the `microvm.storeDisk` image with O_DIRECT,
        bypassing the host page cache like `microvm.volumes.*.direct`.
        The guest caches the store disk itself, so the host copy is
        normally redundant.

        Enabled by default on the hypervisors that support it:
        ${lib.concatStringsSep ", " self-lib.hypervisorsWithStoreDiskDirect}.
        Enabling it on any other hypervisor is an error. Set to `false`
        if the store disk lives on a filesystem without O_DIRECT support.
      '';
    };

    systemSymlink = mkOption {
      type = types.bool;
      default = !config.microvm.storeOnDisk;
      description = ''
        Whether to include a symlink of `config.system.build.toplevel` to `share/microvm/system`.
        This is required for commands like `microvm -l` to function but removes reference to the uncompressed store content when using a disk image for the nix store.
      '';
    };

    credentialFiles = mkOption {
      type = with types; attrsOf path;
      default = {};
      description = ''
        Key-value pairs of credential files that will be loaded into the vm using systemd's io.systemd.credential feature.
      '';
      example = literalExpression /* nix */ ''
        {
          SOPS_AGE_KEY = "/run/secrets/guest_microvm_age_key";
        }
      '';
    };
  };

  imports = [
    (lib.mkRemovedOptionModule ["microvm" "balloonMem"] "The balloonMem option has been removed and replaced by the boolean option balloon")
  ];

  config = lib.mkMerge [ {
    microvm.qemu.machine =
      lib.mkIf (lib.elem pkgs.stdenv.hostPlatform.system [ "x86_64-linux" ]) (
        lib.mkDefault "microvm"
      );
  } {
    microvm.qemu.machine =
      lib.mkIf (lib.elem pkgs.stdenv.hostPlatform.system [ "aarch64-linux" "aarch64-darwin" ]) (
        lib.mkDefault "virt"
      );
  } ];
}
