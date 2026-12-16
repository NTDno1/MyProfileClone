#!/usr/bin/env node
'use strict';

/**
 * Idempotent MongoDB Schema (Collections + Indexes) & Master Data Initializer
 * Supports BOTH Local Docker MongoDB and MongoDB Atlas.
 *
 * Required env:
 *   SEED_PROJECT   = "pofology" | "bio-link"
 *   MONGODB_URI    = mongodb://... or mongodb+srv://...
 *   MONGODB_DB     = target database name
 * Optional env:
 *   ADMIN_USERNAME    = user-entered admin username (for bio-link admin_auth seed)
 *   ADMIN_PASSWORD    = user-entered admin password (for bio-link admin_auth seed)
 *   FORCE_RESET_AUTH  = "true" -> update shared_admin_account even if already exists
 *   BIO_CONFIG_FILE   = path to optional local bio-link/data/config.json seed source
 */

const fs = require('fs');
const { MongoClient } = require('mongodb');

const PROJECT = (process.env.SEED_PROJECT || '').trim();
const URI = (process.env.MONGODB_URI || '').trim();
const DB_NAME = (process.env.MONGODB_DB || '').trim();
const ADMIN_USERNAME = (process.env.ADMIN_USERNAME || '').trim();
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD !== undefined ? String(process.env.ADMIN_PASSWORD) : '';
const FORCE_RESET_AUTH = String(process.env.FORCE_RESET_AUTH || '').toLowerCase() === 'true';
const BIO_CONFIG_FILE = (process.env.BIO_CONFIG_FILE || '').trim();

const AUTH_SYNC_VERSION = 'unified_admin_15041911_v3';

async function ensureCollection(db, name) {
  const existing = await db.listCollections({ name }).toArray();
  if (existing.length === 0) {
    await db.createCollection(name);
    return 'created';
  }
  return 'exists';
}

async function ensureIndexSafe(col, keys, opts = {}) {
  try {
    await col.createIndex(keys, opts);
  } catch (err) {
    console.warn(`[WARN] Index skip on ${col.collectionName}: ${err.message}`);
  }
}

function getDefaultBioConfig() {
  if (BIO_CONFIG_FILE && fs.existsSync(BIO_CONFIG_FILE)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(BIO_CONFIG_FILE, 'utf8'));
      if (parsed && typeof parsed === 'object' && parsed.profile) {
        return parsed;
      }
    } catch {}
  }
  return {
    profile: {
      name: 'HIKARI MAEVE',
      subtitle: 'Fashion | Lifestyle | Influencer',
      bio: '',
      quote: "Fashion inspo for the girl who's always on the go",
      avatar: '/media/bio-link/girlfriend-1.jpg',
      verifiedBadge: true
    },
    theme: {
      template: 'template2',
      preset: 'blush-rose',
      primaryColor: '#d97793',
      secondaryColor: '#f7d6e0',
      accentColor: '#b55672',
      bgType: 'image-overlay'
    },
    links: [
      {
        id: 'link-shop',
        title: 'NA 2HAND SHOP',
        subtitle: 'Quan ao 2hand tuyen chon',
        url: '/shop',
        icon: 'bag',
        badge: 'HOT',
        shimmer: true,
        enabled: true,
        clicks: 0
      },
      {
        id: 'link-affiliate',
        title: 'GOC DO XINH & TU DO TUYEN CHON',
        subtitle: '',
        url: '/tu-do',
        icon: 'sparkles',
        badge: 'NEW',
        shimmer: true,
        enabled: true,
        clicks: 0
      }
    ],
    socials: []
  };
}

function getDefaultShopStore() {
  return {
    settings: {
      shopName: 'NA 2HAND',
      heroTitle: 'Goc Do 2Hand Tuyen Chon',
      heroSubtitle: 'Moi mau chi co 1 chiec duy nhat - San ngay keo lo',
      shippingFee: 30000,
      freeShipThreshold: 300000,
      _heroV2Initialized: true
    },
    sizeCharts: [],
    categories: [
      { id: 'cat-ao', name: 'Ao', slug: 'ao', order: 1 },
      { id: 'cat-quan', name: 'Quan - Chan vay', slug: 'quan-chan-vay', order: 2 },
      { id: 'cat-dam', name: 'Dam', slug: 'dam', order: 3 },
      { id: 'cat-phukien', name: 'Phu kien', slug: 'phu-kien', order: 4 }
    ],
    products: [],
    coupons: [],
    orders: [],
    reviews: []
  };
}

function getDefaultAffiliateStore() {
  return {
    profile: {
      title: 'Goc Do Xinh & Tu Do Tuyen Chon',
      subtitle: 'Tong hop cac mon do minh da dung va yeu thich',
      themeTone: 'blush',
      _toneSyncedV2: true
    },
    categories: [
      { id: 'aff-ao', name: 'Ao', order: 1 },
      { id: 'aff-quan', name: 'Quan - Chan vay', order: 2 },
      { id: 'aff-dam', name: 'Dam', order: 3 },
      { id: 'aff-phukien', name: 'Phu kien', order: 4 }
    ],
    items: [],
    totalViews: 0,
    totalClicks: 0
  };
}

async function seedPofology(db) {
  const cols = ['analytics', 'system_settings', 'keepalive_heartbeats'];
  const statusMap = {};
  for (const c of cols) {
    statusMap[c] = await ensureCollection(db, c);
  }

  // Indexes
  await ensureIndexSafe(db.collection('analytics'), { timestamp: -1 });
  await ensureIndexSafe(db.collection('analytics'), { ip: 1, timestamp: -1 });
  await ensureIndexSafe(db.collection('analytics'), { path: 1 });

  // Idempotent master data ($setOnInsert never overwrites existing production records)
  await db.collection('system_settings').updateOne(
    { _id: 'mongo_monitor_config' },
    {
      $setOnInsert: {
        telegramBotToken: process.env.TELEGRAM_BOT_TOKEN || '',
        telegramChatId: process.env.TELEGRAM_CHAT_ID || '',
        telegramEnabled: false,
        alertThresholdPercent: 80,
        keepAliveEnabled: true,
        dailyReportEnabled: false,
        lastKeepAliveAt: null,
        lastTelegramAlertAt: null,
        lastDailyReportAt: null,
        keepAlivePingCount: 0,
        createdAt: new Date()
      }
    },
    { upsert: true }
  );

  await db.collection('keepalive_heartbeats').updateOne(
    { _id: 'atlas_anti_pause_heartbeat' },
    {
      $setOnInsert: {
        lastPingAt: new Date(),
        pingCount: 1,
        source: 'db-seed-init'
      }
    },
    { upsert: true }
  );

  console.log(`[OK] Da khoi tao xong database '${DB_NAME}' cho du an POFOLOGY (datnguyentien):`);
  for (const c of cols) {
    const cnt = await db.collection(c).countDocuments();
    console.log(`  - Collection '${c}': ${statusMap[c]}, docs=${cnt}`);
  }
}

async function seedBioLink(db) {
  const cols = [
    'bio_config',
    'bio_analytics',
    'admin_auth',
    'shop_state',
    'products',
    'orders',
    'affiliate_state',
    'affiliate_items',
    'keepalive_heartbeats'
  ];
  const statusMap = {};
  for (const c of cols) {
    statusMap[c] = await ensureCollection(db, c);
  }

  // Indexes
  await ensureIndexSafe(db.collection('bio_analytics'), { timestamp: -1 });
  await ensureIndexSafe(db.collection('bio_analytics'), { ip: 1, timestamp: -1 });
  await ensureIndexSafe(db.collection('bio_analytics'), { type: 1 });
  await ensureIndexSafe(db.collection('products'), { id: 1 });
  await ensureIndexSafe(db.collection('products'), { category: 1 });
  await ensureIndexSafe(db.collection('orders'), { orderCode: 1 });
  await ensureIndexSafe(db.collection('orders'), { createdAt: -1 });
  await ensureIndexSafe(db.collection('orders'), { status: 1 });
  await ensureIndexSafe(db.collection('affiliate_items'), { sortOrder: 1 });
  await ensureIndexSafe(db.collection('affiliate_items'), { category: 1 });

  // 1. Admin Auth (ONLY uses user-entered credentials!)
  if (ADMIN_USERNAME && ADMIN_PASSWORD !== '') {
    const authCol = db.collection('admin_auth');
    const authDoc = {
      username: ADMIN_USERNAME,
      password: ADMIN_PASSWORD,
      syncVersion: AUTH_SYNC_VERSION,
      updatedAt: new Date()
    };
    if (FORCE_RESET_AUTH) {
      await authCol.updateOne(
        { _id: 'shared_admin_account' },
        { $set: authDoc },
        { upsert: true }
      );
      console.log(`  [OK] Da dong bo tai khoan Admin bio-link/shop/affiliate (user=${ADMIN_USERNAME}).`);
    } else {
      await authCol.updateOne(
        { _id: 'shared_admin_account' },
        { $setOnInsert: authDoc },
        { upsert: true }
      );
      console.log(`  [OK] Da dam bao tai khoan Admin ton tai (khong ghi de neu da co).`);
    }
  }

  // 2. Bio Config master data (idempotent)
  await db.collection('bio_config').updateOne(
    { _id: 'main_bio_config' },
    {
      $setOnInsert: {
        config: getDefaultBioConfig(),
        updatedAt: new Date()
      }
    },
    { upsert: true }
  );

  // 3. Shop State master data (idempotent)
  await db.collection('shop_state').updateOne(
    { _id: 'na2hand_main_store' },
    {
      $setOnInsert: {
        store: getDefaultShopStore(),
        updatedAt: new Date()
      }
    },
    { upsert: true }
  );

  // 4. Affiliate State master data (idempotent)
  await db.collection('affiliate_state').updateOne(
    { _id: 'na2hand_affiliate_main' },
    {
      $setOnInsert: {
        store: getDefaultAffiliateStore(),
        updatedAt: new Date()
      }
    },
    { upsert: true }
  );

  // 5. Keepalive Heartbeat (idempotent)
  await db.collection('keepalive_heartbeats').updateOne(
    { _id: 'na2hand_keepalive' },
    {
      $setOnInsert: {
        lastPingAt: new Date(),
        pingCount: 1,
        source: 'db-seed-init'
      }
    },
    { upsert: true }
  );

  console.log(`[OK] Da khoi tao xong database '${DB_NAME}' cho du an BIO-LINK (na2hand):`);
  for (const c of cols) {
    const cnt = await db.collection(c).countDocuments();
    console.log(`  - Collection '${c}': ${statusMap[c]}, docs=${cnt}`);
  }
}

async function main() {
  if (!PROJECT || !URI || !DB_NAME) {
    console.error('[ERR] Thieu bien moi truong bat buoc: SEED_PROJECT, MONGODB_URI, MONGODB_DB');
    process.exit(1);
  }

  const client = new MongoClient(URI, {
    serverSelectionTimeoutMS: 10000,
    connectTimeoutMS: 10000
  });

  try {
    await client.connect();
    const db = client.db(DB_NAME);
    await db.command({ ping: 1 });
    console.log(`[OK] Ket noi MongoDB thanh cong -> database '${DB_NAME}'`);

    if (PROJECT === 'pofology') {
      await seedPofology(db);
    } else if (PROJECT === 'bio-link') {
      await seedBioLink(db);
    } else {
      console.error(`[ERR] SEED_PROJECT khong hop le: ${PROJECT}`);
      process.exit(1);
    }
  } finally {
    await client.close().catch(() => {});
  }
}

main().catch((err) => {
  console.error(`[ERR] Loi khi khoi tao DB (${PROJECT}): ${err.message}`);
  process.exit(1);
});
