import Foundation

private struct Options {
    var verbose = false
    var dryRun = false
    var wait = false
    var status = false
    var timeoutSec = 30
    var help = false
}

private func printUsage() {
    let usage = """
    Usage: kvm-switch [--status] [--wait] [--timeout N] [--dry-run] [--verbose] [--help]

      Switch the active USB-C host on a StarTech 129UE KVM dock by sending the
      Genesys SwitchUFP SCSI CDB over USB Mass Storage BOT (05E3:0627 iface 0).

      The Genesys bridge (05E3:0627) stays linked on both Macs. Status keys off
      whether keyboard/mouse are currently routed to this Mac.

      --status      Report whether KVM keyboard/mouse are on this Mac
      --wait        Wait for an unclaimed interface (unplug/replug host cable)
      --timeout N   Wait timeout in seconds (default: 30, used with --wait)
      --dry-run     Discover only; do not switch
      --verbose     Log discovery / USB details to stderr
      --help        Show this help

    Exit codes:
      0  switched / peripherals on this Mac (--status) / found (--dry-run)
      1  standby/inactive — peripherals elsewhere or dock missing
      2  bridge claimed by macOS — use --wait after unplug/replug
      3  USB BOT command failed
      4  usage / internal error

    """
    FileHandle.standardError.write(Data(usage.utf8))
}

private func parseOptions(_ args: [String]) -> Options? {
    var options = Options()
    var index = 0
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--verbose", "-v":
            options.verbose = true
        case "--dry-run":
            options.dryRun = true
        case "--wait", "-w":
            options.wait = true
        case "--status":
            options.status = true
        case "--timeout":
            index += 1
            guard index < args.count, let value = Int(args[index]), value > 0 else {
                fputs("--timeout requires a positive integer\n", stderr)
                return nil
            }
            options.timeoutSec = value
        case "--help", "-h":
            options.help = true
        default:
            fputs("unknown argument: \(arg)\n", stderr)
            return nil
        }
        index += 1
    }
    return options
}

guard let options = parseOptions(Array(CommandLine.arguments.dropFirst())) else {
    printUsage()
    exit(4)
}

if options.help {
    printUsage()
    exit(0)
}

var message = [CChar](repeating: 0, count: 512)
let status: Int32
if options.status {
    status = Int32(HBStatus(options.verbose ? 1 : 0, &message, message.count))
} else if options.wait {
    status = Int32(HBWaitAndSwitch(
        options.dryRun ? 1 : 0,
        options.verbose ? 1 : 0,
        &message,
        message.count,
        Int32(options.timeoutSec)
    ))
} else {
    status = Int32(HBFindAndSwitch(
        options.dryRun ? 1 : 0,
        options.verbose ? 1 : 0,
        &message,
        message.count
    ))
}

let text = String(cString: message)
if !text.isEmpty {
    let stream = status == 0 ? stdout : stderr
    fputs(text + "\n", stream)
}

exit(status)
