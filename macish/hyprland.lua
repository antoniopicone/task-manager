-- Task Manager (qs -c taskmanager): si apre subito flottante e al centro. Senza, per mezzo secondo
-- compare affiancato e vuoto, come un terminale, prima di essere spostato.
-- Da aggiungere a ~/.config/hypr/hyprland.lua
o.window({ class = "^org\\.quickshell$", title = "^Task Manager$" }, { float = true, center = true })
