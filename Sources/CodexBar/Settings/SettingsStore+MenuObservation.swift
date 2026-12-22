extension SettingsStore {
    var menuObservationToken: Int {
        // All computed menu settings read these stored properties. Track their owners directly
        // instead of resolving every setting, credential string, and account map on each rearm.
        _ = self.defaultsState
        _ = self.flagRevision
        _ = self.codexMenuBarPins
        _ = self.providerOrder
        _ = self.providerEnablement
        _ = self.configRevision
        return 0
    }
}
