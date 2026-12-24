// WS-D — git panel (diff / stage / commit / push). This directory is owned by the Git lane.
//
// Add GitPanelProviding conformer files here; they are auto-included (the CommandOS target globs
// App/Sources recursively — no project.yml edit needed). `import CommandOSShell` for the seam +
// ProjectContext. Build git child processes from the shared ProcessLaunchEnvironment (passed into your
// conformer by the integration lane) so credential helpers / SSH / GPG resolve.
//
// Do NOT wire your conformer yourself: the integration lane wires it onto AppModel in
// AppModel.wireLaneConformers().
