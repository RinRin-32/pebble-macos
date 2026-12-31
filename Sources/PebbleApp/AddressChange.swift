import WebKit

/// Another address may be another pebble, also when only the port differs, and
/// cookies do not know ports. So nothing of the old one is kept.
@MainActor
enum AddressChange {
    static func run(
        to address: PebbleAddress, computer: ComputerUse, connection: DeviceConnection, store: WKWebsiteDataStore
    ) async {
        connection.update(address: nil, cookie: nil)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        computer.setAddress(address)
    }
}
