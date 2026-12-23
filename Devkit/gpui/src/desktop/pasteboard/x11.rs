use super::{Changes, Clipboard, Contents, FORMAT_LIMIT, PATIENCE, locked};
use std::{
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, Instant},
};
use x11rb::{
    CURRENT_TIME, NONE,
    connection::{Connection as _, RequestConnection as _},
    errors::{ReplyError, ReplyOrIdError},
    protocol::{
        Event,
        xfixes::{ConnectionExt as _, SelectionEventMask},
        xproto::{
            Atom, AtomEnum, ChangeWindowAttributesAux, ConnectionExt as _, CreateWindowAux, EventMask, PropMode, Property, PropertyNotifyEvent,
            SELECTION_NOTIFY_EVENT, SelectionNotifyEvent, SelectionRequestEvent, Window, WindowClass,
        },
    },
    rust_connection::RustConnection,
    wrapper::ConnectionExt as _,
};

const CHUNK: usize = 1 << 18;

x11rb::atom_manager! {
    Atoms: AtomsCookie {
        ATOM_PAIR,
        CLIPBOARD,
        INCR,
        LOOM_PASTEBOARD,
        MULTIPLE,
        TARGETS,
        TIMESTAMP,
    }
}

struct Owned {
    contents: Vec<(Atom, Arc<[u8]>)>,
    time: u32,
}

#[derive(Default)]
struct Selection {
    own: Option<Owned>,
    foreign: Vec<String>,
}

struct Transfer {
    requestor: Window,
    property: Atom,
    target: Atom,
    data: Arc<[u8]>,
    sent: usize,
}

struct Peer {
    connection: RustConnection,
    window: Window,
    atoms: Atoms,
}

struct Desktop {
    peer: Peer,
    selection: Mutex<Selection>,
}

impl Peer {
    fn connect() -> Option<Self> {
        let (connection, index) = RustConnection::connect(None).ok()?;
        let atoms = Atoms::new(&connection).ok()?.reply().ok()?;
        let root = connection.setup().roots.get(index)?.root;
        let window = Self::window(&connection, root).ok()?;
        Some(Self { connection, window, atoms })
    }

    fn window(connection: &RustConnection, root: Window) -> Result<Window, ReplyOrIdError> {
        let window = connection.generate_id()?;
        let events = CreateWindowAux::new().event_mask(EventMask::PROPERTY_CHANGE);
        connection.create_window(0, window, root, -1, -1, 1, 1, 0, WindowClass::INPUT_ONLY, 0, &events)?.check()?;
        Ok(window)
    }

    fn wait<T>(&self, wanted: impl Fn(Event) -> Option<T>) -> Option<T> {
        let deadline = Instant::now() + PATIENCE;
        while Instant::now() < deadline {
            match self.connection.poll_for_event().ok()? {
                Some(event) => {
                    if let Some(found) = wanted(event) {
                        return Some(found);
                    }
                }
                None => thread::sleep(Duration::from_millis(1)),
            }
        }
        None
    }

    fn fetch(&self, target: Atom, limit: usize) -> Option<Vec<u8>> {
        let (connection, property) = (&self.connection, self.atoms.LOOM_PASTEBOARD);
        connection.convert_selection(self.window, self.atoms.CLIPBOARD, target, property, CURRENT_TIME).ok()?.check().ok()?;
        let answered = self.wait(|event| match event {
            Event::SelectionNotify(e) if e.target == target => Some(e.property),
            _ => None,
        })?;
        if answered == NONE {
            return None;
        }
        let take = || connection.get_property(true, self.window, property, AtomEnum::ANY, 0, u32::MAX / 4).ok()?.reply().ok();
        let found = connection.get_property(false, self.window, property, AtomEnum::ANY, 0, 0).ok()?.reply().ok()?;
        if found.type_ != self.atoms.INCR {
            return if found.bytes_after as usize <= limit { Some(take()?.value) } else { None };
        }
        take()?;
        let mut received = Vec::new();
        loop {
            self.wait(|event| match event {
                Event::PropertyNotify(e) if e.atom == property && e.state == Property::NEW_VALUE => Some(()),
                _ => None,
            })?;
            let chunk = take()?.value;
            if chunk.is_empty() {
                return Some(received);
            }
            if received.len() + chunk.len() > limit {
                return None;
            }
            received.extend(chunk);
        }
    }

    fn formats(&self) -> Option<Vec<String>> {
        let targets = self.fetch(self.atoms.TARGETS, FORMAT_LIMIT * 4)?;
        let atoms = targets.as_chunks::<4>().0.iter().map(|bytes| u32::from_ne_bytes(*bytes));
        let names: Vec<_> = atoms.map(|atom| self.connection.get_atom_name(atom)).collect::<Result<_, _>>().ok()?;
        Some(names.into_iter().filter_map(|name| String::from_utf8(name.reply().ok()?.name).ok()).collect())
    }
}

impl Desktop {
    fn owner(&self) -> Result<Window, ReplyError> {
        Ok(self.peer.connection.get_selection_owner(self.peer.atoms.CLIPBOARD)?.reply()?.owner)
    }

    fn changed(&self, changes: Changes) -> Result<(), ReplyError> {
        let owner = self.owner()?;
        if owner == self.peer.window {
            return Ok(());
        }
        let formats = if owner == NONE { Vec::new() } else { Peer::connect().and_then(|peer| peer.formats()).unwrap_or_default() };
        let mut selection = locked(&self.selection);
        if self.owner()? != owner {
            return Ok(());
        }
        let lost = selection.own.take().is_some();
        let had = !std::mem::replace(&mut selection.foreign, formats.clone()).is_empty();
        drop(selection);
        if lost || had || owner != NONE {
            changes.publish(&formats);
        }
        Ok(())
    }

    fn convert(&self, requestor: Window, target: Atom, property: Atom, transfers: &mut Vec<Transfer>) -> Result<bool, ReplyError> {
        let (connection, atoms) = (&self.peer.connection, &self.peer.atoms);
        let selection = locked(&self.selection);
        let Some(own) = &selection.own else { return Ok(false) };
        if target == atoms.TARGETS {
            let known = [atoms.TARGETS, atoms.TIMESTAMP, atoms.MULTIPLE].into_iter();
            let targets: Vec<_> = known.chain(own.contents.iter().map(|(target, _)| *target)).collect();
            connection.change_property32(PropMode::REPLACE, requestor, property, AtomEnum::ATOM, &targets)?.check()?;
        } else if target == atoms.TIMESTAMP {
            connection.change_property32(PropMode::REPLACE, requestor, property, AtomEnum::INTEGER, &[own.time])?.check()?;
        } else {
            let Some((_, data)) = own.contents.iter().find(|(offered, _)| *offered == target) else { return Ok(false) };
            if data.len() <= CHUNK.min(connection.maximum_request_bytes() / 2) {
                connection.change_property8(PropMode::REPLACE, requestor, property, target, data)?.check()?;
            } else {
                let events = ChangeWindowAttributesAux::new().event_mask(EventMask::PROPERTY_CHANGE | EventMask::STRUCTURE_NOTIFY);
                connection.change_window_attributes(requestor, &events)?.check()?;
                let size = data.len().try_into().unwrap_or(u32::MAX);
                connection.change_property32(PropMode::REPLACE, requestor, property, atoms.INCR, &[size])?.check()?;
                transfers.retain(|transfer| (transfer.requestor, transfer.property) != (requestor, property));
                transfers.push(Transfer { requestor, property, target, data: Arc::clone(data), sent: 0 });
            }
        }
        Ok(true)
    }

    fn convert_all(&self, requestor: Window, property: Atom, transfers: &mut Vec<Transfer>) -> Result<bool, ReplyError> {
        let (connection, pair) = (&self.peer.connection, self.peer.atoms.ATOM_PAIR);
        let list = connection.get_property(false, requestor, property, pair, 0, FORMAT_LIMIT as u32 * 2)?.reply()?;
        let mut pairs: Vec<u32> = list.value32().into_iter().flatten().collect();
        for [target, property] in pairs.as_chunks_mut::<2>().0 {
            if *target == self.peer.atoms.MULTIPLE || *property == NONE || !self.convert(requestor, *target, *property, transfers)? {
                *property = NONE;
            }
        }
        connection.change_property32(PropMode::REPLACE, requestor, property, pair, &pairs)?.check()?;
        Ok(true)
    }

    fn answer(&self, event: &SelectionRequestEvent, transfers: &mut Vec<Transfer>) -> Result<(), ReplyError> {
        let property = if event.property == NONE { event.target } else { event.property };
        let converted = if event.selection != self.peer.atoms.CLIPBOARD {
            Ok(false)
        } else if event.target == self.peer.atoms.MULTIPLE {
            self.convert_all(event.requestor, property, transfers)
        } else {
            self.convert(event.requestor, event.target, property, transfers)
        };
        let reply = SelectionNotifyEvent {
            response_type: SELECTION_NOTIFY_EVENT,
            sequence: 0,
            time: event.time,
            requestor: event.requestor,
            selection: event.selection,
            target: event.target,
            property: if converted.unwrap_or(false) { property } else { NONE },
        };
        self.peer.connection.send_event(false, event.requestor, EventMask::NO_EVENT, reply)?.check()
    }

    fn proceed(&self, event: &PropertyNotifyEvent, transfers: &mut Vec<Transfer>) -> Result<(), ReplyError> {
        let waiting = |transfer: &Transfer| (transfer.requestor, transfer.property) == (event.window, event.atom);
        let Some(index) = transfers.iter().position(waiting) else { return Ok(()) };
        let connection = &self.peer.connection;
        let transfer = &mut transfers[index];
        let end = transfer.data.len().min(transfer.sent + CHUNK.min(connection.maximum_request_bytes() / 2));
        let chunk = &transfer.data[transfer.sent..end];
        let written = connection.change_property8(PropMode::REPLACE, event.window, event.atom, transfer.target, chunk)?.check();
        let finished = chunk.is_empty() || written.is_err();
        transfer.sent = end;
        if finished {
            transfers.swap_remove(index);
        }
        written
    }

    fn follow(&self, refresh: mpsc::SyncSender<()>) {
        let mut transfers = Vec::new();
        while let Ok(event) = self.peer.connection.wait_for_event() {
            let _ = match event {
                Event::XfixesSelectionNotify(e) => {
                    if e.owner == self.peer.window {
                        if let Some(own) = locked(&self.selection).own.as_mut() {
                            own.time = e.selection_timestamp;
                        }
                    } else {
                        let _ = refresh.try_send(());
                    }
                    Ok(())
                }
                Event::SelectionRequest(e) => self.answer(&e, &mut transfers),
                Event::PropertyNotify(e) if e.state == Property::DELETE => self.proceed(&e, &mut transfers),
                Event::DestroyNotify(e) => {
                    transfers.retain(|transfer| transfer.requestor != e.window);
                    Ok(())
                }
                _ => Ok(()),
            };
        }
    }

    fn take(&self, contents: Contents) -> Result<bool, ReplyError> {
        let (connection, window) = (&self.peer.connection, self.peer.window);
        let names: Vec<_> = contents.iter().map(|(name, _)| connection.intern_atom(false, name.as_bytes())).collect::<Result<_, _>>()?;
        let targets: Vec<Atom> = names.into_iter().map(|name| name.reply().map(|reply| reply.atom)).collect::<Result<_, _>>()?;
        let contents: Vec<_> = targets.into_iter().zip(contents).map(|(target, (_, data))| (target, data)).collect();
        let mut selection = locked(&self.selection);
        let owner = if contents.is_empty() { NONE } else { window };
        connection.set_selection_owner(owner, self.peer.atoms.CLIPBOARD, CURRENT_TIME)?.check()?;
        let accepted = self.owner()? == owner;
        if accepted {
            *selection = Selection { own: (owner == window).then_some(Owned { contents, time: CURRENT_TIME }), foreign: Vec::new() };
        }
        Ok(accepted)
    }
}

struct Shared(Arc<Desktop>);

impl Clipboard for Shared {
    fn formats(&self) -> Vec<String> {
        locked(&self.0.selection).foreign.clone()
    }

    fn read(&self, format: &str, limit: usize) -> Option<Vec<u8>> {
        let peer = Peer::connect()?;
        let target = peer.connection.intern_atom(true, format.as_bytes()).ok()?.reply().ok()?.atom;
        if target == NONE { None } else { peer.fetch(target, limit) }
    }

    fn offer(&self, contents: Contents) -> bool {
        self.0.take(contents).unwrap_or(false)
    }
}

pub fn connect(changes: Changes) -> Option<Box<dyn Clipboard>> {
    let peer = Peer::connect()?;
    peer.connection.xfixes_query_version(5, 0).ok()?.reply().ok()?;
    let events = SelectionEventMask::SET_SELECTION_OWNER | SelectionEventMask::SELECTION_WINDOW_DESTROY | SelectionEventMask::SELECTION_CLIENT_CLOSE;
    peer.connection.xfixes_select_selection_input(peer.window, peer.atoms.CLIPBOARD, events).ok()?.check().ok()?;
    let desktop = Desktop { peer, selection: Mutex::default() };
    if desktop.owner().ok()? != NONE {
        locked(&desktop.selection).foreign = Peer::connect()?.formats().unwrap_or_default();
    }
    let desktop = Arc::new(desktop);
    let (refresh, requests) = mpsc::sync_channel(1);
    let observer = Arc::clone(&desktop);
    thread::Builder::new().name("loom-pasteboard-formats".into()).spawn(move || {
        while requests.recv().is_ok() {
            let _ = observer.changed(changes);
        }
    }).ok()?;
    let follower = Arc::clone(&desktop);
    thread::Builder::new().name("loom-pasteboard".into()).spawn(move || follower.follow(refresh)).ok()?;
    Some(Box::new(Shared(desktop)))
}
