#!/bin/sh
# Megatouch tablet remote: start the web page service (port 8080) now and at every boot.
# Run once from the MiSTer Scripts menu. Running it again does no harm.
# The page only shows the game while the Megatouch core runs with OSD "Tablet remote" = On.

DIR=/media/fat/megatouch_remote
STARTUP=${STARTUP:-/media/fat/linux/user-startup.sh}
PIDFILE=/tmp/mtremote.pid
START="[ -e $DIR/megatouch_remote.py ] && start-stop-daemon -S -b -m -p $PIDFILE -x /bin/sh -- -c \"cd $DIR && exec nice -n 10 python3 megatouch_remote.py 8080 > /tmp/mtremote.log 2>&1\""

if [ ! -e "$DIR/megatouch_remote.py" ]; then
	echo "$DIR/megatouch_remote.py not found."
	echo "Unzip the Megatouch XL release to the root of the SD card first."
	exit 1
fi

# 1. Start at boot: add a block to linux/user-startup.sh (created if missing), once.
if grep -q "megatouch_remote: BEGIN" "$STARTUP" 2>/dev/null; then
	echo "Start at boot: already set up in $STARTUP"
else
	[ -e "$STARTUP" ] || printf '#!/bin/sh\n\necho "***" $1 "***"\n' > "$STARTUP"
	{
		echo ""
		echo "# megatouch_remote: BEGIN (tablet web page for the Megatouch core, port 8080)"
		echo "$START"
		echo "# megatouch_remote: END"
	} >> "$STARTUP"
	echo "Start at boot: added to $STARTUP"
fi

# 2. Start now, unless it already runs.
if [ -e $PIDFILE ] && kill -0 "$(cat $PIDFILE)" 2>/dev/null; then
	echo "Service: already running"
else
	sh -c "$START"
	sleep 2
	if [ -e $PIDFILE ] && kill -0 "$(cat $PIDFILE)" 2>/dev/null; then
		echo "Service: started"
	else
		echo "Service: did not start, see /tmp/mtremote.log"
		exit 1
	fi
fi

IP=$(ip -4 -o addr show scope global 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4; exit}')
echo ""
echo "Open http://${IP:-<mister>}:8080/ on the tablet."
echo "In the core's OSD, set Tablet remote (port 8080) = On."
