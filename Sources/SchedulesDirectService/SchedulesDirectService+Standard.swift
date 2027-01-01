import Foundation
import CoreModels
import CoreSecureStore

public extension SchedulesDirectService {
    static func standard(namespace: String?) -> SchedulesDirectService {
        SchedulesDirectService(
            namespace: namespace,
            secureStore: KeychainStore(service: "com.plozz.app.schedulesdirect", userIndependent: false)
        )
    }
}
