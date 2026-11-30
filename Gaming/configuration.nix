{ config, pkgs, lib, unstable, ... }:
let
	# me3 0.13 lives on unstable; stable currently ships an older me3.
	elden-ring-convergence = pkgs.callPackage ../pkgs/elden-ring-convergence {
		me3 = unstable.me3;
	};

	# Permanent MACs (do not rely on wlan0/wlan1 ordering).
	intelWifiMac = "94:53:FF:CA:32:C1";   # AX210 @ 05:00.0
	realtekWifiMac = "BC:C7:46:9E:4E:61"; # RTL8852CE @ 07:00.0
in
{
	imports = [
	  ./hardware-configuration.nix
	  ../nvidia.nix
	];

	# Keep Firefox on the NVIDIA PRIME path; Realtek firmware overlay is gone
	# now that AX210 is the primary NIC.
	nixpkgs.overlays = [
		(self: super: {
			firefox = super.writeShellScriptBin "firefox" ''
				export DRI_PRIME=1
				export __NV_PRIME_RENDER_OFFLOAD=1
				exec ${super.firefox}/bin/firefox "$@"
			'';
		})
	];

    # Root storage
	fileSystems."/" = {
		device = "/dev/disk/by-uuid/0b37b873-339c-4603-91bb-bede66755562";
		fsType = "ext4";
	};
	swapDevices = [{ 
		device = "/swapfile"; 
		size = 8192;
	}];

	boot.kernel.sysctl = {
		"vm.swappiness" = 1;
		"vm.vfs_cache_pressure" = 50;
		"vm.dirty_ratio" = 15;

		"net.ipv4.tcp_congestion_control" = "bbr";
		"net.core.default_qdisc" = "fq";
		"net.ipv4.tcp_fastopen" = 3;
		"net.ipv4.tcp_mtu_probing" = 1;
		"net.core.rmem_max" = 16777216;
		"net.core.wmem_max" = 16777216;
	};

	boot.kernelModules = [ "kvm-amd" "kvm-intel" "tcp_bbr" ];

	# Realtek stays loaded as cold standby. These only matter when rtw89 is
	# actually used; they do not affect iwlwifi.
	boot.kernelParams = [
		"rtw89_core.disable_ps_mode=Y"
		"rtw89_pci.disable_aspm_l1=Y"
		"rtw89_pci.disable_aspm_l1ss=Y"
		"rtw89_pci.disable_clkreq=Y"
	];
	boot.extraModprobeConfig = ''
		options rtw89_core disable_ps_mode=Y
		options rtw89_pci disable_aspm_l1=Y disable_aspm_l1ss=Y disable_clkreq=Y
		options cfg80211 ieee80211_regdom=PL
	'';

	# BT still off — coexistence with either WiFi card is not worth it here.
	hardware.bluetooth.enable = false;
	boot.blacklistedKernelModules = [ "btusb" "btrtl" "btintel" "btbcm" "btmtk" ];

	# iwd + light roaming so we can move to a stronger BSS of the same SSID.
	# Periodic scan was disabled for rtw89 lag; AX210 handles it fine.
	networking.networkmanager.wifi.backend = "iwd";
	networking.wireless.iwd.settings = {
		General = {
			AddressRandomization = "disabled";
			RoamThreshold = "-70";
			RoamThreshold5G = "-75";
		};
		Scan = {
			DisablePeriodicScan = false;
		};
		Network = {
			EnableIPv6 = true;
			RoutePriorityOffset = 300;
		};
	};

	networking.networkmanager = {
		settings = {
			connectivity.enabled = false;
			connection."wifi.powersave" = 2;
			# Prefer the device that last had a successful connection; MAC
			# binding below still forces Intel first when both are present.
			device."wifi.scan-rand-mac-address" = false;
		};
		insertNameservers = [ "1.1.1.1" "1.0.0.1" ];
	};

	# Intel primary (high priority), Realtek standby (low). No BSSID pin so
	# NM/iwd can pick the strongest BSS of UPC29324E7. Hotspots stay off.
	system.activationScripts.wifi-profile-tuning = lib.stringAfter [ "setupSecrets" ] ''
		nmcli="${pkgs.networkmanager}/bin/nmcli"
		common_wifi_opts() {
			$nmcli connection modify "$1" \
				802-11-wireless.band a \
				802-11-wireless.bssid "" \
				802-11-wireless.mac-address-randomization 0 \
				802-11-wireless-security.key-mgmt wpa-psk \
				802-11-wireless-security.proto rsn \
				802-11-wireless-security.pairwise ccmp \
				802-11-wireless-security.group ccmp \
				802-11-wireless-security.pmf disable \
				802-11-wireless-security.auth-alg open \
				802-11-wireless.powersave 2 \
				ipv4.ignore-auto-dns yes \
				ipv4.dns "1.1.1.1 1.0.0.1" \
				ipv6.ignore-auto-dns yes \
				ipv6.dns "2606:4700:4700::1111 2606:4700:4700::1001" \
				connection.autoconnect yes \
				connection.interface-name "" \
				|| true
		}

		# Prefer existing home profiles; bind them to Intel.
		for id in UPC29324E7 wifi-wlp7s0-1; do
			if $nmcli connection show "$id" &>/dev/null; then
				common_wifi_opts "$id"
				$nmcli connection modify "$id" \
					802-11-wireless.mac-address "${intelWifiMac}" \
					connection.autoconnect-priority 200 \
					|| true
			fi
		done

		# Cold-standby profile on Realtek — same SSID, much lower priority.
		# Created once by cloning the Intel profile when missing.
		fallback_id="UPC29324E7-realtek"
		if ! $nmcli connection show "$fallback_id" &>/dev/null; then
			if $nmcli connection show "UPC29324E7" &>/dev/null; then
				$nmcli connection clone "UPC29324E7" "$fallback_id" 2>/dev/null || true
			elif $nmcli connection show "wifi-wlp7s0-1" &>/dev/null; then
				$nmcli connection clone "wifi-wlp7s0-1" "$fallback_id" 2>/dev/null || true
			fi
		fi
		if $nmcli connection show "$fallback_id" &>/dev/null; then
			common_wifi_opts "$fallback_id"
			$nmcli connection modify "$fallback_id" \
				802-11-wireless.mac-address "${realtekWifiMac}" \
				connection.autoconnect-priority 10 \
				|| true
		fi

		for id in "Galaxy M217924" "Galaxy M2195DF" wifi-wlp7s0; do
			$nmcli connection modify "$id" connection.autoconnect no 2>/dev/null || true
		done
	'';

	# Host-specific PRIME / compositor (baseline NVIDIA lives in ../nvidia.nix)
	hardware.nvidia = {
		forceFullCompositionPipeline = true;
		prime = {
			reverseSync.enable = true;
			amdgpuBusId = "PCI:16:0:0";
			nvidiaBusId = "PCI:1:0:0";
		};
	};

	sops.defaultSopsFile = ./secrets.yaml;

	environment.systemPackages = [
		elden-ring-convergence
		pkgs.iw
	];

	# Optional: pin Steam so Elden Ring does not silently jump to an
	# unsupported patch while Convergence lags behind (check Nexus notes).
	# Set Auto-update → "Only update this game when I launch it" in Steam
	# properties for Elden Ring if Convergence is not yet on the latest patch.
}
