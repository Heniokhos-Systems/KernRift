# typed: false
# frozen_string_literal: true

# Homebrew formula for KernRift. Lives in the tap Heniokhos-Systems/homebrew-kernrift
# as Formula/kernrift.rb, so users run:
#   brew install heniokhos-systems/kernrift/kernrift
class Kernrift < Formula
  desc "Self-hosted systems language compiler for kernel and bare-metal development"
  homepage "https://kernrift.org"
  version "2.13.0"
  license "Apache-2.0"

  REL = "https://github.com/Heniokhos-Systems/KernRift/releases/download/v#{version}".freeze
  RAW = "https://raw.githubusercontent.com/Heniokhos-Systems/KernRift/v#{version}".freeze

  # kr is packaging/kr.sh (the wrapper that runs kr-bin), from the tag like std/; same file on every platform.
  resource "kr_sh" do
    url "#{RAW}/packaging/kr.sh"
    sha256 "c8108dfeddd04b9c4d9f36545c03614217c0a74cb13551ef85477be0afc5e314"
  end

  on_macos do
    on_arm do
      url "#{REL}/krc-macos-arm64"
      sha256 "586d193f079a9403cdaa1be5437a260fa0e5f1495be3cbef06abc8b91d8dd11f"
      resource "kr-bin" do
        url "#{REL}/kr-macos-arm64"
        sha256 "d2b1d2d1fd4e074416ba88c0c33a8ae224022ddbfa825483f106c6d3fe7120c2"
      end
    end
    on_intel do
      url "#{REL}/krc-macos-x86_64"
      sha256 "2693ce4c3caac30742aa37c3d1e9e2254166ef890488c1e16f321ca4e31870bb"
      resource "kr-bin" do
        url "#{REL}/kr-macos-x86_64"
        sha256 "94271bbb3daa45bd54286cd2f9662963137e6157e18da932b63a2b4ee01dafb8"
      end
    end
  end

  on_linux do
    on_arm do
      url "#{REL}/krc-linux-arm64"
      sha256 "db8ae4ceced0ddefb66467dcd1a098e9053845fde2caa29ef31c39ac6d9e9009"
      resource "kr-bin" do
        url "#{REL}/kr-linux-arm64"
        sha256 "dda35d6985f734e1f57156df54a4113753092c21645816a3773ea36f8b97ee7b"
      end
    end
    on_intel do
      url "#{REL}/krc-linux-x86_64"
      sha256 "016b137d0878bc92f166da9ca0b992ed8e7fcacce5a4135e6a4210c315e8c444"
      resource "kr-bin" do
        url "#{REL}/kr-linux-x86_64"
        sha256 "20d96911fa248a6381cce74f6197d25c2e18774daff78e29ab4c75c0c026b441"
      end
    end
  end

  def install
    # The stable download IS the krc binary.
    bin.install stable.url.split("/").last => "krc"

    # The `make install` layout, as every POSIX channel: kr-bin is the runner, kr the wrapper that runs it
    # (both checksum-verified via the resources above). A download is not executable: chmod both.
    resource("kr-bin").stage { bin.install Dir["*"].first => "kr-bin" }
    resource("kr_sh").stage { bin.install Dir["*"].first => "kr" }
    chmod 0755, [bin/"krc", bin/"kr-bin", bin/"kr"]

    # Standard library. krc searches Homebrew's prefix (share/kernrift) as of
    # v2.8.30, so installing here needs no wrapper or KR_STDLIB.
    std = share/"kernrift/std"
    std.mkpath
    %w[
      alloc android apexrift args color console cstr fb fixedpoint fmt
      font fw_cfg fw_cfg_mmio gc_init gmc gmc_constants gpu_activate
      gpu_cp_load gpu_imu_load gpu_mes_load gpu_mes_queue gpu_navi32
      gpu_pm4 gpu_portable gpu_queue gpu_rlc_load gzip heap_bump idt io
      log map math math_float mem memfast mouse net pci pci_core
      pci_ecam pci_port ps2 ramfb serial sha256 string sys time
      uart_16550 uart_pl011 vec vga_text widget win32 x86
    ].each do |m|
      system "curl", "-fsSL", "-o", std/"#{m}.kr", "#{RAW}/std/#{m}.kr"
    end
  end

  test do
    # Importing a stdlib module is the real test: it only compiles if the
    # formula installed std/ where krc searches (the Homebrew prefix — the
    # reason v2.8.30 added that path). A builtin-only program would pass even
    # with the stdlib missing, so it must import.
    (testpath/"t.kr").write <<~KR
      import "std/io.kr"
      fn main() -> uint64 {
          return 0
      }
    KR
    system bin/"krc", "t.kr", "-o", "t.krbo"
    assert_predicate testpath/"t.krbo", :exist?
    assert_match "2.13.0", shell_output("#{bin}/krc --version")
    # kr is the wrapper: it must find kr-bin beside it and pass --version through
    assert_match "2.13.0", shell_output("#{bin}/kr --version")
  end
end
