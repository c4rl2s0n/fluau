-- Classic counter: pure Lua state; button handlers are Lua functions
-- (runtime registers reserved `action` events — no on_event required).
-- Copy comes from ARB via the injected `strings` global.
local count = 0

function render()
  return ui.Column {
    spacing = 12,
    crossAxisAlignment = enums.CrossAxisAlignmentPreset.stretch,
    children = {
      ui.Text { text = strings.title, size = enums.TextSize.large, weight = enums.FontWeightPreset.bold },
      ui.Text {
        text = strings.countLabel({ count = count }),
        size = enums.TextSize.large,
        color = enums.TextColor.primary,
      },
      ui.Button {
        text = strings.increment,
        onPressed = function()
          count = count + 1
          host.log.debug(strings.title)
        end,
      },
      ui.Button {
        text = strings.decrement,
        onPressed = function()
          count = count - 1
        end,
      },
      ui.Button {
        text = strings.reset,
        onPressed = function()
          count = 0
        end,
      },
    },
  }
end
