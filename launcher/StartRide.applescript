-- Start Ride: one button that starts or stops the whole indoor-riding setup.
--
-- If MyWhoosh or WhooshHUD is running, it quits both. Otherwise it routes MyWhoosh's Link address to this Mac
-- (asking for the admin password only when the route is missing, e.g. after a
-- restart), then opens WhooshHUD and MyWhoosh.
--
-- The Link address is read from WhooshHUD's own settings (it records the address
-- MyWhoosh calls), so nothing here is specific to one network.
--
-- Build: osacompile -o ~/Desktop/"Start Ride.app" launcher/StartRide.applescript

set rideOn to (do shell script "pgrep -x WhooshHUD >/dev/null || pgrep -f 'MyWhoosh Indoor Cycling App.app/Contents/MacOS' >/dev/null && echo yes || echo no")

if rideOn is "yes" then
	try
		tell application "MyWhoosh Indoor Cycling App" to quit
	end try
	do shell script "pkill -x WhooshHUD || true"
	display notification "MyWhoosh and WhooshHUD closed" with title "Ride stopped"
else
	set linkIP to (do shell script "defaults read local.whooshhud routedIP 2>/dev/null || defaults read local.whooshhud lastLinkIP 2>/dev/null || true")
	if linkIP is not "" then
		set hasRoute to (do shell script "ifconfig lo0 | grep -c 'inet " & linkIP & " ' || true") as integer
		if hasRoute is 0 then
			do shell script "/sbin/ifconfig lo0 alias " & quoted form of linkIP & " 255.255.255.255" with administrator privileges
		end if
	end if
	do shell script "open -a \"$HOME/Applications/WhooshHUD.app\""
	delay 1
	do shell script "open -a 'MyWhoosh Indoor Cycling App'"
end if
