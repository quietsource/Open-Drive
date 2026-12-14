# Package
version       = "1.0.0"
author        = "Open Drive"
description   = "Open Drive for Windows and macOS (Nim-WebUI): your files as a real drive, plus the Open Drive interface."
license       = "GPL-3.0-only"
srcDir        = "src"
bin           = @["opendrive_desktop"]

# Dependencies
requires "nim >= 2.0.0"
requires "https://github.com/webui-dev/nim-webui@#head"
