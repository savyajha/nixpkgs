{ lib, ... }:
{
  name = "systemd-networkd-units";

  nodes.machine =
    { pkgs, lib, ... }:
    {
      networking.useNetworkd = true;
      networking.useDHCP = false;

      systemd.network.packages = [
        (pkgs.writeTextDir "lib/systemd/network/30-pkg.network" ''
          [Match]
          Name=dummy0

          [Network]
          Address=10.98.0.1/24
        '')
      ];

      systemd.network.netdevs = {
        "20-dummy0".netdevConfig = {
          Name = "dummy0";
          Kind = "dummy";
        };
        "20-dummy1".netdevConfig = {
          Name = "dummy1";
          Kind = "dummy";
        };
        "20-ve-test" = {
          netdevConfig = {
            Name = "ve-test";
            Kind = "veth";
          };
          peerConfig.Name = "vp-test";
        };
      };

      systemd.network.links."50-dummy1" = {
        matchConfig.OriginalName = "dummy1";
        linkConfig.MTUBytes = "1400";
      };

      systemd.network.networks = {
        "30-pkg".address = [ "10.98.0.2/24" ];
        "40-new".matchConfig.Name = "nothing0";
        "45-explicit" = {
          overrideStrategy = "asDropin";
          matchConfig.Name = "nothing1";
        };
        "80-container-ve".address = [ "10.99.0.1/32" ];
        "80-6rd-tunnel".enable = false;
      };

      specialisation.reload.configuration = {
        systemd.network.networks."30-pkg".address = lib.mkForce [ "10.98.0.3/24" ];
      };

      specialisation.link.configuration = {
        systemd.network.links."50-dummy1".linkConfig.MTUBytes = lib.mkForce "1300";
      };
    };

  testScript =
    { nodes, ... }:
    ''
      d = "/etc/systemd/network"
      machine.wait_for_unit("systemd-networkd.service")

      with subtest("units without an upstream file are plain files"):
          machine.succeed(f"test -L {d}/40-new.network")
          machine.fail(f"test -e {d}/40-new.network.d")

      with subtest("asDropin always creates a drop-in"):
          machine.succeed(f"test -e {d}/45-explicit.network.d/overrides.conf")
          machine.fail(f"test -e {d}/45-explicit.network")

      with subtest("units named like a systemd file extend it"):
          machine.succeed(f"test -e {d}/80-container-ve.network.d/overrides.conf")
          machine.succeed(f"test $(readlink -f {d}/80-container-ve.network) = ${nodes.machine.systemd.package}/lib/systemd/network/80-container-ve.network")
          machine.succeed("ip link set vp-test up")
          machine.wait_until_succeeds("ip -4 addr show dev ve-test | grep -q 10.99.0.1/32")
          machine.wait_until_succeeds("ip -4 addr show dev ve-test | grep -qE 'inet .*/28'")
          print(machine.succeed("networkctl status ve-test --no-pager | grep -A2 'Network File'"))

      with subtest("disabled units mask the systemd file"):
          machine.succeed(f"test $(readlink -f {d}/80-6rd-tunnel.network) = /dev/null")

      with subtest("units named like a package file extend it"):
          machine.succeed(f"test -L {d}/30-pkg.network")
          machine.succeed(f"test -e {d}/30-pkg.network.d/overrides.conf")
          machine.wait_until_succeeds("ip -4 addr show dev dummy0 | grep -q 10.98.0.1/24")
          machine.wait_until_succeeds("ip -4 addr show dev dummy0 | grep -q 10.98.0.2/24")

      with subtest("all of systemd's network files are installed"):
          upstream = machine.succeed("ls -1 ${nodes.machine.systemd.package}/lib/systemd/network").split()
          installed = machine.succeed(f"ls -1 {d}").split()
          missing = {f for f in upstream if not f.endswith(".example")} - set(installed)
          assert not missing, f"missing from {d}: {missing}"

      with subtest("systemd's default link file still applies"):
          machine.succeed("udevadm info /sys/class/net/eth0 | grep -q 'ID_NET_LINK_FILE=.*99-default.link'")

      with subtest("link files apply"):
          machine.wait_until_succeeds("test $(cat /sys/class/net/dummy1/mtu) = 1400")

      with subtest("changing a drop-in reloads networkd"):
          before = machine.succeed("systemctl show -P InvocationID systemd-networkd.service")
          machine.succeed("${nodes.machine.system.build.toplevel}/specialisation/reload/bin/switch-to-configuration test")
          machine.wait_until_succeeds("ip -4 addr show dev dummy0 | grep -q 10.98.0.3/24")
          after = machine.succeed("systemctl show -P InvocationID systemd-networkd.service")
          assert before == after, "systemd-networkd was restarted instead of reloaded"

      with subtest("udev applies a changed link file"):
          machine.succeed("${nodes.machine.system.build.toplevel}/specialisation/link/bin/switch-to-configuration test")
          machine.succeed("udevadm control --reload")
          machine.succeed("udevadm trigger --action=add --settle /sys/class/net/dummy1")
          machine.wait_until_succeeds("test $(cat /sys/class/net/dummy1/mtu) = 1300")
    '';
}
