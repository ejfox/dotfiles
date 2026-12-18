from talon import Module, actions, cron

mod = Module()
_release = None


@mod.action_class
class Actions:
    def mouse_clutch_down():
        """Hold-to-talk: wake Talon straight into dictation."""
        global _release
        if _release:
            cron.cancel(_release)
            _release = None
        actions.speech.enable()
        actions.mode.disable("sleep")
        actions.mode.disable("command")
        actions.mode.enable("dictation")

    def mouse_clutch_up():
        """Let go: sleep after a short tail so the last word isn't clipped."""
        global _release
        _release = cron.after("400ms", _sleep)


def _sleep():
    global _release
    _release = None
    actions.speech.disable()
