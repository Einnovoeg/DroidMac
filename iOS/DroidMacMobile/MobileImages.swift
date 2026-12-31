import UIKit

// The networking core hands around bytes so it can also run on macOS in the
// end-to-end harness. Only the app decodes them into images.
extension RemoteClient {
    var frame: UIImage? {
        guard let frameData else { return nil }
        return UIImage(data: frameData)
    }
}

extension RemoteClient.MobileApp {
    var icon: UIImage? {
        guard let iconData else { return nil }
        return UIImage(data: iconData)
    }
}
