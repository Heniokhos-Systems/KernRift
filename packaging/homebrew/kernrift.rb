# typed: false
# frozen_string_literal: true

# Homebrew formula for KernRift. Lives in the tap Heniokhos-Systems/homebrew-kernrift
# as Formula/kernrift.rb, so users run:
#   brew install heniokhos-systems/kernrift/kernrift
class Kernrift < Formula
  desc "Self-hosted systems language compiler for kernel and bare-metal development"
  homepage "https://kernrift.org"
  version "2.12.0"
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
      sha256 "4fb4fa4d8d854e64d4b30b8aceb1a2cb9b27fde4a5c40ced447c2c0dc77a9fb2"
      resource "kr-bin" do
        url "#{REL}/kr-macos-arm64"
        sha256 "3985a691e3cfb6e3cc8fc5e9dcc892cc200bf9e581fc1937198af850a620e123"
      end
    end
    on_intel do
      url "#{REL}/krc-macos-x86_64"
      sha256 "fb96ee20db2c939157fcb5dd857b32da4cc4b50fa64c0bd4664fc5477fae5e96"
      resource "kr-bin" do
        url "#{REL}/kr-macos-x86_64"
        sha256 "634335d5df20e0ae0304de376171e8073da6fa709e25737b11a53f2c5a86c4fa"
      end
    end
  end

  on_linux do
    on_arm do
      url "#{REL}/krc-linux-arm64"
      sha256 "ef0af37a71ed2f8c8dc3e352a7366f984f03f4a0a0aad8998e51063c6b6f7f61"
      resource "kr-bin" do
        url "#{REL}/kr-linux-arm64"
        sha256 "0482ebd4e6f4ceeab01133d381cd7af619e3df829b751ec28f88d6830c2712dd"
      end
    end
    on_intel do
      url "#{REL}/krc-linux-x86_64"
      sha256 "bc236a92dd70301cf501a4fc7e5a5b866c33a8c28213828f0c3451c0f9f13476"
      resource "kr-bin" do
        url "#{REL}/kr-linux-x86_64"
        sha256 "5bea4d1a8811e309334f238e4ee1204a1064fc461fbd8183fa8591609b8096bb"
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
    assert_match "2.12.0", shell_output("#{bin}/krc --version")
    # kr is the wrapper: it must find kr-bin beside it and pass --version through
    assert_match "2.12.0", shell_output("#{bin}/kr --version")
  end
end
