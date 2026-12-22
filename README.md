# Stämma

En personlig assistent i mobilen och på en Galaxy Watch Active. Servern finns inte i det här repot.

- `App/` iPhone-appen i SwiftUI, för iOS 26
- `Island/` och `Shared/` låsskärmen och Dynamic Island
- `klocka/` klockappen i C för Tizen
- `Tests/` och `UITests/` proven, bara med påhittat innehåll
- `verktyg/` installationen på telefonen och hemlighetskollen

`xcodegen generate` skapar Xcode-projektet. Varje push till `main` bygger appen på GitHub och lägger den på grenen `app`.
Starta med `-demo` för att titta runt utan server.
