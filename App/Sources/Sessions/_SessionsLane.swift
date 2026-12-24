// WS-B — live agent sessions. This directory is owned by the Sessions lane.
//
// Add SessionPaneHosting conformer files here; they are auto-included (the CommandOS target globs
// App/Sources recursively — no project.yml edit needed). `import SwiftTerm` is available for the
// terminal view, and `import CommandOSShell` for the seam + ProjectContext.
//
// Do NOT wire your conformer yourself: the integration lane wires it onto AppModel in
// AppModel.wireLaneConformers(), passing AppModel.launchEnvironment (and any libs) to your init.
