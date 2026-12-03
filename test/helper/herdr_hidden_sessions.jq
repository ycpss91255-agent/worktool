.sessions | all(.name != "host-only" and (.running | not))
