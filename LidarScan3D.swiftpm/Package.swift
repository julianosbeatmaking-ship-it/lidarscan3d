// swift-tools-version: 5.9
// Ouvrir ce dossier « LidarScan3D.swiftpm » avec Xcode (Mac) ou Swift Playgrounds.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "LidarScan3D",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "LidarScan3D",
            targets: ["AppModule"],
            bundleIdentifier: "com.monnom.lidarscan3d", // remplace « monnom » par ce que tu veux
            teamIdentifier: "",                          // choisi ensuite dans Xcode > Signing
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.phone, .pad],
            supportedInterfaceOrientations: [.portrait],
            capabilities: [
                .camera(purposeString: "La caméra et le LiDAR servent à scanner des objets en 3D.")
            ],
            appCategory: .utilities
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
