import CoreMediaIO
import Foundation

let providerSource = HikCamProviderSource(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
