import ProjectDescription

let project = Project(
    name: "MoePeekPlus",
    settings: .settings(
        base: [
            "INFOPLIST_KEY_LSUIElement": "YES",
            "INFOPLIST_KEY_NSAccessibilityUsageDescription":
                "MoePeekPlus needs accessibility access to read selected text.",
            "INFOPLIST_KEY_NSScreenCaptureUsageDescription":
                "MoePeekPlus needs screen capture for OCR recognition and translation.",
            "SWIFT_STRICT_CONCURRENCY": "complete",
        ],
        configurations: [
            .debug(name: "Debug", xcconfig: "Configurations/Signing.xcconfig"),
            .release(name: "Release", xcconfig: "Configurations/Signing.xcconfig"),
        ]
    ),
    targets: [
        .target(
            name: "MoePeekPlus",
            destinations: .macOS,
            product: .app,
            bundleId: "com.zac.MoePeekPlus",
            deploymentTargets: .macOS("15.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "MoePeekPlus",
                "CFBundleDevelopmentRegion": "en",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "CFBundleURLTypes": [
                    [
                        "CFBundleURLName": "com.zac.MoePeekPlus",
                        "CFBundleURLSchemes": ["moepeekplus", "mopeekplus"],
                    ],
                ],
                "NSAppTransportSecurity": [
                    "NSAllowsArbitraryLoads": true,
                    "NSAllowsLocalNetworking": true,
                ],
                "SUFeedURL": "https://github.com/zhuzhuyule/MoePeekPlus/releases/latest/download/appcast.xml",
                "SUPublicEDKey": "veOOaGblu31UNpP3+fr+Zd6IXElJQTzunkpbatDTWbM=",
                "SUEnableAutomaticChecks": true,
                "SUScheduledCheckInterval": 604800,
            ]),
            sources: ["Sources/**"],
            resources: ["Resources/**"],
            entitlements: .file(path: "Entitlements/MoePeekPlus.entitlements"),
            dependencies: [
                .external(name: "KeyboardShortcuts"),
                .external(name: "Defaults"),
                .external(name: "Textual"),
                .external(name: "Sparkle"),
                .sdk(name: "z", type: .library),
            ],
            settings: .settings(
                base: [
                    "CODE_SIGN_STYLE": "$(MOEPEEKPLUS_CODE_SIGN_STYLE)",
                    "CODE_SIGN_IDENTITY": "$(MOEPEEKPLUS_CODE_SIGN_IDENTITY)",
                    "DEVELOPMENT_TEAM": "$(MOEPEEKPLUS_DEVELOPMENT_TEAM)",
                    "MARKETING_VERSION": "0.22.0",
                    "CURRENT_PROJECT_VERSION": "1",
                ],
                configurations: [
                    .debug(name: "Debug", xcconfig: "Configurations/Signing.xcconfig"),
                    .release(
                        name: "Release",
                        settings: [
                            "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
                            "DEAD_CODE_STRIPPING": "YES",
                            "DEPLOYMENT_POSTPROCESSING": "YES",
                            "STRIP_INSTALLED_PRODUCT": "YES",
                            "STRIP_STYLE": "all",
                            "STRIP_SWIFT_SYMBOLS": "YES",
                            "SWIFT_COMPILATION_MODE": "wholemodule",
                            "SWIFT_OPTIMIZATION_LEVEL": "-Osize",
                        ],
                        xcconfig: "Configurations/Signing.xcconfig"
                    ),
                ]
            )
        ),
        .target(
            name: "MoePeekPlusTests",
            destinations: .macOS,
            product: .unitTests,
            bundleId: "com.zac.MoePeekPlusTests",
            deploymentTargets: .macOS("15.0"),
            sources: ["Tests/**"],
            dependencies: [
                .target(name: "MoePeekPlus"),
            ]
        ),
    ]
)
