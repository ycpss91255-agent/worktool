.sessions
| type == "array"
  and any(.name == "default" and .default == true)
  and all(.name != "host-only" and .running == false)
