"""Patch only the disposable glide-pairing build tree."""
from pathlib import Path

src = Path('Rust/DeviceHubFFI/src')
protocol = src / 'protocol.rs'
text = protocol.read_text()
anchor = """    let mut next_capture = tokio::time::Instant::now();
    let result = 'probe: loop {"""
insert = """    let mut next_capture = tokio::time::Instant::now();
    // An adapter clone shares the authenticated tunnel. Keep the launch future
    // pinned across screenshots and drop it with the input loop on disconnect.
    let launches = quick_launch::serve(adapter.clone(), handshake.clone());
    tokio::pin!(launches);
    let result = 'probe: loop {"""
select = "                _ = cancellation.changed() => break 'probe Ok(()),"
if text.count(anchor) != 1 or text.count(select) != 1:
    raise SystemExit('Unexpected screenshot loop')
text = text.replace(anchor, insert).replace(select, select + """
                _ = &mut launches => unreachable!("launch worker never completes"),""")
(src / 'quick_launch.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/quick-launch.rs').read_bytes())
protocol.write_text(text + '\ninclude!("quick_launch.rs");\n')

# Attach the release acknowledgement inside the disposable native transport.
(src / 'key_completion.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/key-completion.rs').read_bytes())
session = src / 'session.rs'
def replace_once(text, before, after):
    if text.count(before) != 1:
        raise SystemExit('Unexpected keyboard path: ' + before)
    return text.replace(before, after)
text = replace_once(session.read_text(), '    Keyboard(KeyboardIntent),',
                    '    Keyboard(KeyboardIntent, Option<KeyCompletion>),')
text = replace_once(text, 'self.enqueue_input(generation, ControlCommand::Keyboard(intent), "keyboard_input")',
    '''let completion = if matches!(&intent, KeyboardIntent::Tap { .. }) {
            NEXT_KEY.lock().ok().and_then(|mut slot| slot.take())
        } else { None };
        self.enqueue_input(generation, ControlCommand::Keyboard(intent, completion), "keyboard_input")''')
session.write_text(text + '\ninclude!("key_completion.rs");\n')
text = protocol.read_text().replace('ControlCommand::Keyboard(_)', 'ControlCommand::Keyboard(_, _)')
text = replace_once(text, 'ControlCommand::Keyboard(KeyboardIntent::Tap { .. })',
                    'ControlCommand::Keyboard(KeyboardIntent::Tap { .. }, _)')
text = replace_once(text, 'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 })',
                    'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 }, None)')
text = replace_once(text, 'ControlCommand::Keyboard(intent) =>', 'ControlCommand::Keyboard(intent, completion) =>')
text = replace_once(text, 'handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await',
    '''handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await?;
            if let Some(key) = completion { key.released(); }
            Ok(())''')
protocol.write_text(text)
