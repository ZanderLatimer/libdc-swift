// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "LibDCSwift",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "LibDCSwift",
            targets: ["LibDCSwift"]
        ),
        .library(
            name: "LibDCBridge",
            targets: ["LibDCBridge"]
        )
    ],
    targets: [
        .target(
            name: "Clibdivecomputer",
            path: "libdivecomputer",
            // Autotools files, and the transports that cannot work in an iOS
            // app. The drivers all stay: dc_device_open refers to every one.
            exclude: [
                "Makefile.am",
                "NEWS",
                "README",
                "configure.ac",
                "libdivecomputer.pc.in",
                "include/libdivecomputer/Makefile.am",
                "include/libdivecomputer/version.h.in",
                "src/Makefile.am",
                "src/libdivecomputer.symbols",
                "src/bluetooth.c",
                "src/irda.c",
                "src/serial_posix.c",
                "src/socket.c",
                "src/usb.c",
                "src/usbhid.c"
            ],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include/libdivecomputer"),
                .headerSearchPath("src"),
                .define("HAVE_PTHREAD_H"),
                // Without this the drivers' diagnostics are compiled out.
                // Nothing is logged until a handler is set.
                .define("ENABLE_LOGGING"),
                // Vendored code is not edited to silence warnings. SwiftPM's
                // -DDEBUG collides with libdivecomputer's DEBUG log macro, and
                // upstream narrows size_t to unsigned int throughout.
                .disableWarning("macro-redefined"),
                .disableWarning("shorten-64-to-32")
            ]
        ),
        .target(
            name: "LibDCBridge",
            dependencies: ["Clibdivecomputer"],
            path: "Sources/LibDCBridge",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("../../libdivecomputer/src")
            ],
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "LibDCSwift",
            dependencies: ["LibDCBridge", "Clibdivecomputer"],
            path: "Sources/LibDCSwift",
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Foundation")
            ]
        ),
        .testTarget(
            name: "LibDCSwiftTests",
            dependencies: ["LibDCSwift", "LibDCBridge", "Clibdivecomputer"],
            path: "Tests/LibDCSwiftTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
