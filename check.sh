#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
swiftc -module-cache-path "$PWD/build/ModuleCache" MacDirStat/Scanner.swift MacDirStat/ScanIssues.swift MacDirStat/Treemap.swift Tests/Checks.swift -o build/check
build/check
swiftc -module-cache-path "$PWD/build/ModuleCache" MacDirStat/Scanner.swift MacDirStat/ScanIssues.swift MacDirStat/Model.swift MacDirStat/ScanArchive.swift MacDirStat/DiskAccess.swift MacDirStat/FileTrail.swift MacDirStat/PathWarning.swift Tests/NavigationChecks.swift -o build/navigation-check
build/navigation-check
swiftc -module-cache-path "$PWD/build/ModuleCache" MacDirStat/Scanner.swift MacDirStat/ScanIssues.swift MacDirStat/Model.swift MacDirStat/ScanArchive.swift MacDirStat/FileTrail.swift MacDirStat/PathWarning.swift MacDirStat/AppCatalog.swift MacDirStat/Removal.swift MacDirStat/ApplicationsView.swift Tests/ReleaseChecks.swift -o build/release-check
build/release-check
