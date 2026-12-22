on run argv
  set {procName, label} to argv
  tell application "System Events" to tell process procName
    repeat with e in (entire contents of window 1 as list)
      if class of e is button then
        set ident to ""
        try
          set ident to value of attribute "AXIdentifier" of e
        end try
        if (name of e is label) or (description of e is label) or (ident is label) then
          click e
          return "pressed " & label
        end if
      end if
    end repeat
  end tell
  error label & " button missing"
end run
