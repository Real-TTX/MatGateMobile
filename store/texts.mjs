// The texts of MatGate in the App Store, as they stand in App Store Connect (docs/RELEASE.md › The App Store). `node store/texts.mjs` checks them against Apple's
// limits. A change is made here first. Nothing in here promises what the app does not do; the account for App Review is on the demo server only, never in here.
export const common = {
  bundle: 'info.schmoldt.matgate', copyright: '2026 Matthias Schmoldt', categories: ['UTILITIES', 'BUSINESS'], colors: ['#1fa37a', '#0a7d57', '#053f2c'],
  urls: { support: 'https://matthix.de/app-support#matgate', privacy: 'https://matthix.de/datenschutz#matgate-app' },
  reviewNotes: `MatGate is a client for remote desktops and terminals (RDP, VNC, SSH). It connects to computers of the person using it, either directly or through a MatGate server they run themselves (github.com/Real-TTX/MatGate). For this review there is a demo server with a small Linux desktop:

1. Tap "Add server" (German: "Server hinzufügen").
2. Enter the address demo-matgate.schmoldt.it and tap "Continue".
3. The app shows a code. Tap "Open MatGate" ("MatGate öffnen"), sign in with the user name and the password given above, compare the code and allow the device.
4. Close the page. The app goes on by itself. "Connections" now has the folder "Demo" with three connections: a Linux desktop by RDP, the same by VNC and a terminal by SSH.

What to try: open "Linux-Desktop (RDP)". The picture is moved and clicked like a trackpad; the bar has the keyboard, special keys, the clipboard and the end of the session.

Without a server: "Start on this device" ("Auf diesem Gerät loslegen") adds a computer of your own network by its address; nothing is needed for that but the computer itself. The app shows the screen of a computer the person has access to; it sells nothing and offers no store or streaming of apps. Signing in to a MatDesk server for remote support is optional and not needed here.

The demo server is ours, holds invented data only and cannot be reached from there to anything else.

ABOUT THE APP (the questions of guideline 2.1)

Purpose and audience: for people who look after computers, at work or at home, and need to reach them from an iPhone or iPad: a Windows PC, a Linux server, a Raspberry Pi. It replaces one app each for RDP, VNC and SSH.

Account: none is needed, and none can be made in the app. An account on a MatGate server is given by the person who runs that server.

VPN: none. The app has no VPN functionality. It does not use the Network Extension framework, has no entitlement for it, installs no VPN configuration and neither routes nor sees the traffic of other apps. No user information is collected or shared using VPN. The word appears only in hints such as "without encryption: only in your own network or through a VPN", meaning a VPN the person has already from somebody else.

External services: none of ours and none of others. The app talks only to the computers and to the MatGate or MatDesk server the person enters. No payment, no advertising, no analytics, no AI.

Regions: the same functions in all countries; English and German.

Regulated industry, protected material: none.

In-app purchases: none. The app is free.`,
};

export const texts = {
  de: {
    name: 'MatGate',
    subtitle: 'Fernzugriff per RDP, VNC, SSH',
    promotional: 'Dein Rechner im Büro, der Server im Keller, das Terminal unterwegs: antippen und arbeiten. Direkt in deinem Netz oder über deinen MatGate-Server.',
    keywords: 'Remote Desktop,Fernsteuerung,Windows,Linux,Terminal,Server,Homeoffice,Bildschirm,Admin,Konsole',
    description: `MatGate bringt deine Rechner auf iPhone und iPad: Windows und Linux mit Bild, Server im Terminal.

Du kannst sofort anfangen. Ohne Konto und ohne eigenen Server verbindest du dich direkt mit den Rechnern in deinem Netz.

VERBINDEN
• RDP für Windows-Rechner und Terminalserver
• VNC für Linux, Raspberry Pi und Geräte mit VNC-Server
• SSH-Terminal mit Passwort oder Schlüssel (Ed25519, ECDSA)
• Ordner, Favoriten und zuletzt benutzte Verbindungen

ARBEITEN
• Tippen und ziehen wie auf einem Trackpad oder direkt mit dem Finger
• Tastenleiste mit Esc, Tab, Strg, Alt, Windows und F-Tasten
• Zwischenablage in beide Richtungen
• Mehrere Sitzungen gleichzeitig, und nach einem Netzwechsel verbindet sich MatGate neu
• Auf dem iPad mit Reitern, Maus, Trackpad und Tastatur

MIT EINEM MATGATE-SERVER
• Die Verbindungen deines MatGate-Servers stehen neben deinen eigenen
• Seine Passwörter bleiben auf dem Server
• Dazu Datenbanken und Websites, die dort eingerichtet sind
• MatGate ist quelloffen: github.com/Real-TTX/MatGate

SICHER
• Eigene Passwörter liegen im Schlüsselbund deines Geräts
• Unbekannte Zertifikate und Host-Schlüssel zeigt MatGate dir, bevor es sich verbindet
• Keine Werbung, kein Tracking

Du brauchst einen Rechner, der RDP, VNC oder SSH anbietet und den du benutzen darfst.`,
    shots: {
      '1-session': ['Dein Desktop, überall', 'Windows und Linux auf iPhone und iPad'],
      '2-home': ['Alle Rechner griffbereit', 'Antippen, und du bist verbunden'],
      '3-terminal': ['Terminal für unterwegs', 'SSH mit allen Tasten, die du brauchst'],
      '5-keyboard': ['Tippen wie am Rechner', 'Mit Esc, Tab, Strg, Alt und F-Tasten'],
      '4-library': ['Ordnung für viele Rechner', 'Ordner, Favoriten und zuletzt benutzt'],
      '6-database': ['Auch für Datenbanken', 'Tabellen ansehen über deinen MatGate-Server'],
    },
    ipadShots: { '5-keyboard': null }, // (the iPad has a keyboard of its own)
  },
  en: {
    urls: { support: 'https://matthix.de/app-support-en#matgate', privacy: 'https://matthix.de/app-privacy#matgate' }, // (instead of the German pages above)
    name: 'MatGate',
    subtitle: 'Remote access: RDP, VNC, SSH',
    promotional: 'Your computer at work, the server in the basement, a terminal on the go: tap and work. Straight in your network or through your MatGate server.',
    keywords: 'remote desktop,control,Windows,Linux,terminal,server,home office,screen,admin,console,shell',
    description: `MatGate brings your computers to iPhone and iPad: Windows and Linux with their screen, servers in a terminal.

You can begin at once. Without an account and without a server you connect straight to the computers in your network.

CONNECT
• RDP for Windows computers and terminal servers
• VNC for Linux, Raspberry Pi and devices with a VNC server
• SSH terminal with a password or a key (Ed25519, ECDSA)
• Folders, favourites and the connections used last

WORK
• Tap and drag as on a trackpad, or directly with your finger
• A key bar with Esc, Tab, Ctrl, Alt, Windows and the function keys
• The clipboard in both directions
• Several sessions at once, and MatGate reconnects after a change of network
• On the iPad with tabs, a mouse, a trackpad and a keyboard

WITH A MATGATE SERVER
• The connections of your MatGate server stand beside your own
• Its passwords stay on the server
• Databases and websites that are set up there, too
• MatGate is open source: github.com/Real-TTX/MatGate

SECURE
• Your own passwords are in the keychain of your device
• MatGate shows you unknown certificates and host keys before it connects
• No advertising, no tracking

You need a computer that offers RDP, VNC or SSH and that you are allowed to use.`,
    shots: {
      '1-session': ['Your desktop, anywhere', 'Windows and Linux on iPhone and iPad'],
      '2-home': ['All computers at hand', 'One tap, and you are connected'],
      '3-terminal': ['A terminal to go', 'SSH with all the keys you need'],
      '5-keyboard': ['Type as on a computer', 'With Esc, Tab, Ctrl, Alt and function keys'],
      '4-library': ['Order for many computers', 'Folders, favourites and used last'],
      '6-database': ['For databases, too', 'Look at tables through your MatGate server'],
    },
    ipadShots: { '5-keyboard': null }, // (the iPad has a keyboard of its own)
  },
};

const limits = { name: 30, subtitle: 30, promotional: 170, keywords: 100, description: 4000 };

export function check() {
  const problems = [];
  for (const [code, t] of Object.entries(texts)) {
    for (const [field, limit] of Object.entries(limits)) if ([...t[field]].length > limit) problems.push(`${code}.${field}: ${[...t[field]].length} of ${limit}`);
    const taken = new Set(`${t.name} ${t.subtitle}`.toLowerCase().split(/[^\p{L}\p{N}]+/u));
    for (const word of t.keywords.split(',')) if (taken.has(word.toLowerCase())) problems.push(`${code}.keywords: "${word}" is in the name or the subtitle already`);
  }
  if ([...common.reviewNotes].length > 4000) problems.push('reviewNotes');
  return problems;
}

if (process.argv[1]?.endsWith('texts.mjs')) {
  const problems = check();
  if (process.argv[2] === 'json') console.log(JSON.stringify({ common, texts }));
  else for (const [code, t] of Object.entries(texts)) {
    console.log(`\n===== ${code}`);
    for (const field of Object.keys(limits)) console.log(`--- ${field} (${[...t[field]].length}/${limits[field]})\n${t[field]}`);
  }
  if (problems.length) { console.error('\n' + problems.join('\n')); process.exit(1); }
}
