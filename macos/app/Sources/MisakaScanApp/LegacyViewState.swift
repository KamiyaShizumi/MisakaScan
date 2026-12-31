import SwiftUI

// The native State property-wrapper remains available when the standalone 27.x
// Command Line Tools omit Xcode's SwiftUIMacros compiler plugin.
typealias MisakaViewState<Value> = SwiftUI.State<Value>
