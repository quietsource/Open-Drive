# Running the Mac mini host without a display

One-time, with a display or Screen Sharing: System Settings > General > Sharing > **Remote Login: On**
(allow your user, `second`). After that everything below works over the network.

## Connect from Windows (PowerShell)
```
ssh second@192.168.1.132
# passwordless: make a key once, then install it on the Mac
ssh-keygen -t ed25519
type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh second@192.168.1.132 "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
```

## Everyday
| Task | Command |
|---|---|
| Live log | `tail -f ~/Library/Logs/opendrive.log` |
| Is it running? | `sudo launchctl print system/com.opendrive.opend \| head -20` |
| Restart | `sudo launchctl kickstart -k system/com.opendrive.opend` |
| Stop / start | `sudo launchctl bootout system/com.opendrive.opend` / `sudo launchctl bootstrap system /Library/LaunchDaemons/com.opendrive.opend.plist` |
| Audit log | `tail -n 50 ~/Library/Application\ Support/OpenDrive/audit.jsonl` |
| Disk / drive | `df -h /Volumes/*` |
| Reboot | `sudo shutdown -r now` |

## Never sleep, come back after a power cut
```
sudo pmset -a sleep 0 disksleep 0 displaysleep 0 womp 1 autorestart 1
```

## Admin page from your PC (it only listens on the Mac itself)
```
ssh -L 7779:localhost:7779 second@192.168.1.132
```
then open https://localhost:7779 on your PC.

## Update Open Drive remotely
```
scp open-drive-main.zip second@192.168.1.132:~
ssh -t second@192.168.1.132 "unzip -oq open-drive-main.zip && cd open-drive-main && sh packaging/macos/update.sh"
```
Full Disk Access must stay granted to `/usr/local/bin/opend`; if a new binary loses it, files on the external drive 503.
If you need to grant it with no display, enable Screen Sharing once:
`sudo /System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/Resources/kickstart -activate -configure -access -on -privs -all -restart -agent -menu`
then connect with the Finder/VNC viewer to 192.168.1.132.

## Windows WebDAV diagnostics
After updating, try the mapping, then: `grep dav.challenge ~/Library/Application\ Support/OpenDrive/audit.jsonl | tail`
shows what the Windows client sent (auth scheme and user-agent).
