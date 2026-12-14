const express = require('express');
const sqlite3 = require('sqlite3').verbose();
const bcrypt = require('bcryptjs');
const jwt = require('jsonwebtoken');
const fs = require('fs');
const { OAuth2Client } = require('google-auth-library');
require('dotenv').config();

const app = express();
const PORT = process.env.PORT || 3000;
const CONF_FILE = '/etc/aloooz.conf';
let CONF = JSON.parse(fs.readFileSync(CONF_FILE, 'utf8'));

const db = new sqlite3.Database('/opt/aloooz-hosting/data.db');
db.serialize(() => {
    db.run(`CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, google_id TEXT, email TEXT, name TEXT, role TEXT DEFAULT 'user', blocked INTEGER DEFAULT 0)`);
    db.run(`CREATE TABLE IF NOT EXISTS admins (id INTEGER PRIMARY KEY, username TEXT UNIQUE, password TEXT)`);
    db.run(`CREATE TABLE IF NOT EXISTS plans (id INTEGER PRIMARY KEY, name TEXT, price REAL, description TEXT, active INTEGER DEFAULT 1)`);
    db.run(`CREATE TABLE IF NOT EXISTS orders (id INTEGER PRIMARY KEY, user_id INTEGER, plan_id INTEGER, status TEXT DEFAULT 'pending', payment_method TEXT, created_at DATETIME DEFAULT CURRENT_TIMESTAMP)`);
    db.run(`CREATE TABLE IF NOT EXISTS reviews (id INTEGER PRIMARY KEY, user_id INTEGER, content TEXT, rating INTEGER, approved INTEGER DEFAULT 0, created_at DATETIME DEFAULT CURRENT_TIMESTAMP)`);
    db.get(`SELECT COUNT(*) as c FROM admins`, (e, r) => {
        if (r.c === 0) {
            const hash = bcrypt.hashSync(CONF.adminPass, 10);
            db.run(`INSERT INTO admins (username, password) VALUES (?, ?)`, [CONF.adminUser, hash]);
        }
    });
    db.run(`INSERT INTO plans (name, price, description) SELECT 'Basic', 9.99, 'Basic Plan' WHERE NOT EXISTS (SELECT 1 FROM plans WHERE name='Basic')`);
    db.run(`INSERT INTO plans (name, price, description) SELECT 'Pro', 29.99, 'Pro Plan' WHERE NOT EXISTS (SELECT 1 FROM plans WHERE name='Pro')`);
});

app.use(express.json());
app.use(express.static('/opt/aloooz-hosting/public'));

const gClient = new OAuth2Client(CONF.googleClientId);

function verifyAdmin(req, res, next) {
    try {
        const t = req.headers.authorization?.split(' ')[1];
        if (!t) return res.status(401).json({ error: 'No token' });
        const d = jwt.verify(t, CONF.jwtSecret);
        if (d.role !== 'admin') return res.status(403).json({ error: 'Not admin' });
        req.admin = d; next();
    } catch { res.status(401).json({ error: 'Invalid token' }); }
}

// ============ AUTH ============
app.post('/api/admin/login', (req, res) => {
    const { username, password } = req.body;
    db.get(`SELECT * FROM admins WHERE username = ?`, [username], (e, row) => {
        if (!row || !bcrypt.compareSync(password, row.password))
            return res.status(401).json({ error: 'Invalid credentials' });
        const token = jwt.sign({ id: row.id, role: 'admin' }, CONF.jwtSecret, { expiresIn: '24h' });
        res.json({ token });
    });
});

app.post('/api/auth/google', async (req, res) => {
    try {
        const t = await gClient.verifyIdToken({ idToken: req.body.credential, audience: CONF.googleClientId });
        const { sub, email, name } = t.getPayload();
        db.get(`SELECT * FROM users WHERE google_id = ?`, [sub], (e, u) => {
            if (u) {
                if (u.blocked) return res.status(403).json({ error: 'Account blocked' });
                return res.json({ success: true, user: u });
            }
            db.run(`INSERT INTO users (google_id, email, name) VALUES (?,?,?)`, [sub, email, name], function() {
                res.json({ success: true, user: { id: this.lastID, email, name, role: 'user' } });
            });
        });
    } catch { res.status(401).json({ error: 'Invalid token' }); }
});

// ============ PUBLIC ============
app.get('/api/plans', (_, res) => db.all(`SELECT * FROM plans WHERE active=1`, [], (e, r) => res.json(r || [])));
app.get('/api/reviews', (_, res) =>
    db.all(`SELECT reviews.*, users.name FROM reviews JOIN users ON reviews.user_id = users.id WHERE reviews.approved=1 ORDER BY reviews.created_at DESC`, [], (e, r) => res.json(r || []))
);
app.post('/api/reviews', (req, res) => {
    const { userId, content, rating } = req.body;
    db.run(`INSERT INTO reviews (user_id, content, rating) VALUES (?,?,?)`, [userId, content, rating],
        function() { res.json({ id: this.lastID }); });
});
app.post('/api/orders', (req, res) => {
    const { userId, planId, payment_method } = req.body;
    db.run(`INSERT INTO orders (user_id, plan_id, payment_method) VALUES (?,?,?)`, [userId, planId, payment_method || 'manual'],
        function() { res.json({ id: this.lastID, status: 'pending' }); });
});
app.get('/api/config', (_, res) => {
    res.json({
        siteName: CONF.siteName, siteLogo: CONF.siteLogo, currency: CONF.currency,
        payment: { stripe: !!CONF.stripeKey, paypal: !!CONF.paypalClientId, manual: CONF.manualPayment },
        googleClientId: CONF.googleClientId
    });
});

// ============ ADMIN: PLANS ============
app.get('/api/admin/plans', verifyAdmin, (_, res) => db.all(`SELECT * FROM plans`, [], (e, r) => res.json(r || [])));
app.post('/api/admin/plans', verifyAdmin, (req, res) => {
    const { name, price, description } = req.body;
    db.run(`INSERT INTO plans (name, price, description) VALUES (?,?,?)`, [name, price, description],
        function() { res.json({ id: this.lastID }); });
});
app.put('/api/admin/plans/:id', verifyAdmin, (req, res) => {
    const { name, price, description, active } = req.body;
    db.run(`UPDATE plans SET name=?, price=?, description=?, active=? WHERE id=?`,
        [name, price, description, active ? 1 : 0, req.params.id], () => res.json({ ok: true }));
});
app.delete('/api/admin/plans/:id', verifyAdmin, (req, res) => {
    db.run(`DELETE FROM plans WHERE id=?`, [req.params.id], () => res.json({ ok: true }));
});

// ============ ADMIN: USERS ============
app.get('/api/admin/users', verifyAdmin, (_, res) => db.all(`SELECT * FROM users`, [], (e, r) => res.json(r || [])));
app.put('/api/admin/users/:id', verifyAdmin, (req, res) => {
    const { role, blocked } = req.body;
    db.run(`UPDATE users SET role=?, blocked=? WHERE id=?`, [role, blocked ? 1 : 0, req.params.id],
        () => res.json({ ok: true }));
});
app.delete('/api/admin/users/:id', verifyAdmin, (req, res) => {
    db.run(`DELETE FROM users WHERE id=?`, [req.params.id], () => res.json({ ok: true }));
});

// ============ ADMIN: ORDERS ============
app.get('/api/admin/orders', verifyAdmin, (_, res) =>
    db.all(`SELECT orders.*, users.name as user_name, plans.name as plan_name
            FROM orders LEFT JOIN users ON orders.user_id=users.id
            LEFT JOIN plans ON orders.plan_id=plans.id ORDER BY orders.id DESC`, [], (e, r) => res.json(r || []))
);
app.put('/api/admin/orders/:id', verifyAdmin, (req, res) => {
    db.run(`UPDATE orders SET status=? WHERE id=?`, [req.body.status, req.params.id], () => res.json({ ok: true }));
});

// ============ ADMIN: REVIEWS ============
app.get('/api/admin/reviews', verifyAdmin, (_, res) =>
    db.all(`SELECT reviews.*, users.name FROM reviews JOIN users ON reviews.user_id=users.id ORDER BY reviews.id DESC`, [], (e, r) => res.json(r || []))
);
app.put('/api/admin/reviews/:id', verifyAdmin, (req, res) => {
    db.run(`UPDATE reviews SET approved=? WHERE id=?`, [req.body.approved ? 1 : 0, req.params.id], () => res.json({ ok: true }));
});
app.delete('/api/admin/reviews/:id', verifyAdmin, (req, res) => {
    db.run(`DELETE FROM reviews WHERE id=?`, [req.params.id], () => res.json({ ok: true }));
});

// ============ ADMIN: SETTINGS ============
app.get('/api/admin/settings', verifyAdmin, (_, res) => {
    const safe = { ...CONF }; delete safe.adminPass; delete safe.jwtSecret;
    res.json(safe);
});
app.post('/api/admin/settings', verifyAdmin, (req, res) => {
    const { siteName, siteLogo, googleClientId, stripeKey, stripeSecret,
            paypalClientId, paypalSecret, manualPayment, currency, cfToken } = req.body;
    if (siteName !== undefined) CONF.siteName = siteName;
    if (siteLogo !== undefined) CONF.siteLogo = siteLogo;
    if (googleClientId !== undefined) CONF.googleClientId = googleClientId;
    if (stripeKey !== undefined) CONF.stripeKey = stripeKey;
    if (stripeSecret !== undefined) CONF.stripeSecret = stripeSecret;
    if (paypalClientId !== undefined) CONF.paypalClientId = paypalClientId;
    if (paypalSecret !== undefined) CONF.paypalSecret = paypalSecret;
    if (manualPayment !== undefined) CONF.manualPayment = manualPayment;
    if (currency !== undefined) CONF.currency = currency;
    if (cfToken !== undefined) CONF.cfToken = cfToken;
    fs.writeFileSync(CONF_FILE, JSON.stringify(CONF, null, 2));
    fs.chmodSync(CONF_FILE, 0o600);
    if (googleClientId) gClient.clientId = googleClientId;
    res.json({ ok: true });
});

// ============ ADMIN: RESET PASSWORD ============
app.post('/api/admin/reset-password', verifyAdmin, (req, res) => {
    const { newUsername, newPassword } = req.body;
    if (!newUsername || !newPassword || newPassword.length < 8)
        return res.status(400).json({ error: 'Invalid input' });
    const hash = bcrypt.hashSync(newPassword, 10);
    db.run(`UPDATE admins SET username=?, password=? WHERE id=?`, [newUsername, hash, req.admin.id], () => {
        CONF.adminUser = newUsername; CONF.adminPass = newPassword;
        fs.writeFileSync(CONF_FILE, JSON.stringify(CONF, null, 2));
        res.json({ ok: true });
    });
});

// ============ PAYMENT ============
app.post('/api/payment/create-checkout', (req, res) => {
    if (!CONF.stripeSecret) return res.json({ success: false, message: 'Stripe not configured' });
    try {
        const stripe = require('stripe')(CONF.stripeSecret);
        stripe.checkout.sessions.create({
            payment_method_types: ['card'],
            line_items: [{
                price_data: {
                    currency: CONF.currency.toLowerCase(),
                    product_data: { name: req.body.planName || 'Plan' },
                    unit_amount: Math.round((req.body.amount || 0) * 100)
                }, quantity: 1
            }],
            mode: 'payment',
            success_url: `https://${CONF.domain}/?paid=1`,
            cancel_url: `https://${CONF.domain}/?cancel=1`,
        }).then(s => res.json({ success: true, url: s.url }))
          .catch(e => res.json({ success: false, message: e.message }));
    } catch (e) { res.json({ success: false, message: e.message }); }
});

app.listen(PORT, '127.0.0.1', () => console.log(`ALOOZ running on port ${PORT}`));