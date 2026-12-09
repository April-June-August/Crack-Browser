// swift-tools-version:5.10
import PackageDescription

// CEF (Chromium Embedded Framework) lives in vendor/cef, fetched by
// scripts/engine/fetch-cef.sh, with its C++ wrapper built by CMake into
// vendor/cef/build/libcef_dll_wrapper.
let cefRoot = "\(Context.packageDirectory)/vendor/cef"

// Same flags CEF uses for its own wrapper (vendor/cef/cmake/cef_variables.cmake),
// so the ABI of the wrapper classes matches.
let cefCXXFlags: [String] = [
    "-fno-exceptions", "-fno-rtti", "-fno-threadsafe-statics",
    "-fobjc-call-cxx-cdtors", "-fno-strict-aliasing",
    "-Wno-unused-parameter", "-Wno-deprecated-declarations",
    "-I", cefRoot,
]

let cefLinkerFlags: [String] = [
    "-L\(cefRoot)/build/libcef_dll_wrapper",
]

let package = Package(
    name: "Crack",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Crack", targets: ["Crack"]),
        .executable(name: "CrackHelper", targets: ["CrackHelper"]),
    ],
    targets: [
        // Objective-C++ bridge between Swift and CEF.
        .target(
            name: "CrackCEF",
            path: "Sources/CrackCEF",
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(cefCXXFlags + ["-fobjc-arc"])],
            linkerSettings: [
                .unsafeFlags(cefLinkerFlags),
                .linkedLibrary("cef_dll_wrapper"),
                .linkedFramework("AppKit"),
                .linkedFramework("IOSurface"),
            ]
        ),
        // Subprocess executable (renderer, GPU, utility...). Bundled five
        // times as "Crack Helper*.app" inside Crack.app/Contents/Frameworks.
        .executableTarget(
            name: "CrackHelper",
            path: "Sources/CrackHelper",
            cxxSettings: [.unsafeFlags(cefCXXFlags)],
            linkerSettings: [
                .unsafeFlags(cefLinkerFlags),
                .linkedLibrary("cef_dll_wrapper"),
                .linkedFramework("AppKit"),
                .linkedFramework("IOSurface"),
            ]
        ),
        // The browser itself: AppKit window, SwiftUI sidebar and command bar.
        .executableTarget(
            name: "Crack",
            dependencies: ["CrackCEF"],
            path: "Sources/Crack",
            swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ],
    swiftLanguageVersions: [.v5],
    cxxLanguageStandard: .cxx20
)
