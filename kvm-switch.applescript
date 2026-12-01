-- Silent Stream Deck entrypoint: no Terminal window.
-- Resolves bin/kvm-switch next to this .app's parent folder.

set appPath to POSIX path of (path to me as text)
set projectDir to do shell script "dirname " & quoted form of appPath
set binary to projectDir & "/bin/kvm-switch"

try
	do shell script "test -x " & quoted form of binary
on error
	display notification "Missing bin/kvm-switch — run make" with title "KVM switch"
	return
end try

try
	do shell script quoted form of binary & " --wait"
	display notification "Switched hosts" with title "KVM switch"
on error errMsg number errNum
	-- do shell script maps shell status into the AppleScript error number.
	if errNum is 2 or errNum is 512 then
		display notification "Bridge claimed — unplug/replug host cable" with title "KVM switch"
	else if errNum is 1 or errNum is 256 then
		display notification "Not active on this Mac (standby)" with title "KVM switch"
	else
		display notification errMsg with title "KVM switch" subtitle ("exit " & errNum)
	end if
end try
