package dev.revamped;

import org.json.JSONArray;
import org.json.JSONObject;
import org.xml.sax.*;
import org.xml.sax.helpers.DefaultHandler;
import javax.xml.parsers.SAXParserFactory;

import java.io.StringReader;
import java.util.*;
import static dev.revamped.PlexWire.*;

/** A directory is never a listening session. Only a verified switch can mint a Profile. */
final class PlexHome {
    static final class Member {
        final String id, title;
        final boolean protectedProfile;
        private Member(String id, String title, boolean locked) {
            this.id = id; this.title = title; protectedProfile = locked;
        }
    }
    static final class Profile {
        final String client, owner, person, name;
        private final String token;
        private Profile(PlexDevice.Device device, Member selected, String credential) {
            client = device.client; owner = device.owner; person = selected.id;
            token = credential; name = selected.title;
        }
        Response resources(PlexWire wire, Gate gate) throws Problem {
            return wire.send(gate, Stage.RESOURCES, ACCOUNT.resolve(
                    "/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1"), client, token, null);
        }
    }
    final List<Member> members;
    private final PlexDevice.Device bootstrap;
    private PlexHome(PlexDevice.Device bootstrap, List<Member> members) {
        this.bootstrap = bootstrap;
        this.members = Collections.unmodifiableList(members);
    }
    static PlexHome directory(PlexWire wire, Gate gate, PlexDevice.Device device) throws Problem {
        if (device.owner == null || device.token == null) throw new Problem(Stage.DIRECTORY, Kind.LOCKED);
        Response response = wire.send(gate, Stage.DIRECTORY, HOME.resolve("/api/home/users"),
                device.client, device.token, null);
        List<Map<String, String>> rows = parse(response.data, false);
        if (rows.isEmpty()) throw new Problem(Stage.DIRECTORY, Kind.EMPTY);
        List<Member> visible = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        for (Map<String, String> row : rows) {
            String id = digits(row.get("id"), Stage.DIRECTORY);
            String flag = row.get("protected");
            if (!seen.add(id) || !Arrays.asList("0", "1", "true", "false").contains(flag)) {
                throw new Problem(Stage.DIRECTORY, Kind.INVALID);
            }
            String title = row.getOrDefault("title", row.getOrDefault("friendlyName",
                    row.getOrDefault("username", "Home member")));
            if (title == null || title.isEmpty() || title.length() > 256 || title.matches(".*\\p{Cntrl}.*")) {
                throw new Problem(Stage.DIRECTORY, Kind.INVALID);
            }
            visible.add(new Member(id, title, "true".equals(flag) || "1".equals(flag)));
        }
        return new PlexHome(device, visible);
    }

    Profile select(PlexWire wire, Gate gate, Member person, char[] pin) throws Problem {
        byte[] body = new byte[person != null && person.protectedProfile ? 8 : 0];
        try {
            if (!members.contains(person)) throw new Problem(Stage.SWITCH, Kind.LOCKED);
            if (person.protectedProfile) {
                if (pin == null || pin.length != 4) throw new Problem(Stage.SWITCH, Kind.LOCKED);
                body[0]='p'; body[1]='i'; body[2]='n'; body[3]='=';
                for (int i = 0; i < 4; i++) {
                    if (pin[i] < '0' || pin[i] > '9') throw new Problem(Stage.SWITCH, Kind.LOCKED);
                    body[i+4] = (byte)pin[i];
                    pin[i] = '\0';
                }
            } else if (pin != null && pin.length > 0) throw new Problem(Stage.SWITCH, Kind.LOCKED);
            Response switched = wire.send(gate, Stage.SWITCH, HOME.resolve("/api/home/users/" + person.id + "/switch"),
                    bootstrap.client, bootstrap.token, body);
            Arrays.fill(body, (byte)0);
            List<Map<String, String>> rows = parse(switched.data, true);
            if (rows.size() != 1) throw new Problem(Stage.SWITCH, Kind.INVALID);
            Map<String, String> row = rows.get(0);
            if (row.containsKey("id") && !person.id.equals(row.get("id"))) throw new Problem(Stage.SWITCH, Kind.MISMATCH);
            String token = checkedToken(row.get("authenticationToken"), Stage.SWITCH);
            if (token.equals(bootstrap.token)) throw new Problem(Stage.SWITCH, Kind.MISMATCH);
            Response identity = wire.send(gate, Stage.VERIFY, HOME.resolve("/api/v2/user"),
                    bootstrap.client, token, null);
            if (!person.id.equals(digits(object(identity, Stage.VERIFY).opt("id"), Stage.VERIFY))) {
                identity.mismatch();
                throw new Problem(Stage.VERIFY, Kind.MISMATCH);
            }
            gate.check(Stage.VERIFY);
            return new Profile(bootstrap, person, token);
        } finally {
            if (pin != null) Arrays.fill(pin, '\0');
            Arrays.fill(body, (byte)0);
        }
    }
    private static List<Map<String, String>> parse(byte[] data, boolean selection) throws Problem {
        Stage stage = selection ? Stage.SWITCH : Stage.DIRECTORY;
        String raw = text(data, stage);
        List<Map<String, String>> result = new ArrayList<>();
        try {
            if (raw.startsWith("<")) {
                // Reject every DTD, entity declaration and external subset before parsing text.
                if (raw.contains("<!") || raw.indexOf('\0') >= 0) throw new Problem(stage, Kind.INVALID);
                SAXParserFactory factory = SAXParserFactory.newInstance();
                factory.setNamespaceAware(false);
                factory.setValidating(false);
                factory.newSAXParser().parse(new InputSource(new StringReader(raw)), new DefaultHandler() {
                    int depth, declared = -1;
                    @Override public InputSource resolveEntity(String pub, String system) throws SAXException {
                        throw new SAXException();
                    }
                    @Override public void startElement(String uri, String local, String name, Attributes attrs) throws SAXException {
                        depth++;
                        if (depth > 16 || attrs.getLength() > 128) throw new SAXException();
                        if (depth == 1 && !selection) {
                            if (!"MediaContainer".equals(name)) throw new SAXException();
                            if (attrs.getValue("size") != null) declared = Integer.parseInt(attrs.getValue("size"));
                            if (declared < -1 || declared > 100) throw new SAXException();
                        } else if (depth == (selection ? 1 : 2)) {
                            if ((!name.equals("User") && !(selection && name.equals("user"))) || result.size() >= 100) {
                                throw new SAXException();
                            }
                            Map<String, String> row = new HashMap<>();
                            for (int i = 0; i < attrs.getLength(); i++) row.put(attrs.getQName(i), attrs.getValue(i));
                            result.add(row);
                        }
                    }
                    @Override public void endElement(String uri, String local, String name) { depth--; }
                    @Override public void endDocument() throws SAXException {
                        if (declared != -1 && declared != result.size()) throw new SAXException();
                    }
                });
            } else {
                Object decoded = json(data, stage);
                if (!(decoded instanceof JSONObject)) throw new Problem(stage, Kind.INVALID);
                JSONObject root = (JSONObject)decoded;
                if (selection) {
                    JSONObject user = root.optJSONObject("user");
                    if (user == null) user = root.optJSONObject("User");
                    result.add(fields(user != null ? user : root));
                } else {
                    JSONObject container = root.optJSONObject("MediaContainer");
                    if (container == null) container = root;
                    JSONArray users = container.optJSONArray("users");
                    if (users == null) users = container.optJSONArray("User");
                    if (users == null || users.length() > 100 || container.optInt("size", users.length()) != users.length()) {
                        throw new Problem(stage, Kind.INVALID);
                    }
                    for (int i = 0; i < users.length(); i++) result.add(fields(users.getJSONObject(i)));
                }
            }
            return result;
        } catch (Exception invalid) { throw new Problem(stage, Kind.INVALID); }
    }
    private static Map<String, String> fields(JSONObject row) {
        Map<String, String> result = new HashMap<>();
        for (String key : new String[]{"id", "title", "friendlyName", "username", "protected", "authenticationToken"}) {
            Object value = row.opt(key);
            if (value != null && value != JSONObject.NULL) {
                result.put(key, value instanceof Boolean ? value.toString() : scalar(value));
            }
        }
        return result;
    }
}
