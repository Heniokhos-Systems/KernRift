# typed: false
# frozen_string_literal: true

# Homebrew formula for KernRift. Lives in the tap Heniokhos-Systems/homebrew-kernrift
# as Formula/kernrift.rb, so users run:
#   brew install heniokhos-systems/kernrift/kernrift
class Kernrift < Formula
  desc "Self-hosted systems language compiler for kernel and bare-metal development"
  homepage "https://kernrift.org"
  version "2.12.1"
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
      sha256 "cbde5b9da41efe73c9900902cc09d66c0f10fbce76b56ca7f2e43746c5f59448"
      resource "kr-bin" do
        url "#{REL}/kr-macos-arm64"
        sha256 "e4accff15eef65a24505d3cebc5f6d81986f807c416b152fb056876571dce2d3"
      end
    end
    on_intel do
      url "#{REL}/krc-macos-x86_64"
      sha256 "7e2077ae6487f0a7dc036e062834ce8ffb90851d7213bb0a1ec9fac3b9f0ebc0"
      resource "kr-bin" do
        url "#{REL}/kr-macos-x86_64"
        sha256 "6b9fc32493ade83cded3b3e6cf4a5b147fb8116122533484ad11746dd3f2f28d"
      end
    end
  end

  on_linux do
    on_arm do
      url "#{REL}/krc-linux-arm64"
      sha256 "7be0a519d5c1c71361e6305f5a14906c8e7aa28252707876c7288fb880b6ffc6"
      resource "kr-bin" do
        url "#{REL}/kr-linux-arm64"
        sha256 "40a8208be7a37cc48cba434855e1c0d3bcde8bcfc91b631a2690accc52c9ccd6"
      end
    end
    on_intel do
      url "#{REL}/krc-linux-x86_64"
      sha256 "96f04d8bd5210ae0658cf126e3ad4479c882330e59fbd760c6f739f9c6e83ed6"
      resource "kr-bin" do
        url "#{REL}/kr-linux-x86_64"
        sha256 "d9895ab0dd2a1d59e4cbd2422fb9ed5737c3f36bd58a8325954cfaf0985f9e33"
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
    assert_match "2.12.1", shell_output("#{bin}/krc --version")
    # kr is the wrapper: it must find kr-bin beside it and pass --version through
    assert_match "2.12.1", shell_output("#{bin}/kr --version")
  end
end
