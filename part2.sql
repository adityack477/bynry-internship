-- Top-level tenant. Everything is scoped to a company.
CREATE TABLE companies (
    id          SERIAL PRIMARY KEY,
    name        VARCHAR(255) NOT NULL,
    created_at  TIMESTAMP DEFAULT NOW()
);
 
 
-- Users: for auth and tracking who made inventory changes
CREATE TABLE users (
    id          SERIAL PRIMARY KEY,
    company_id  INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    email       VARCHAR(255) UNIQUE NOT NULL,
    role        VARCHAR(50) DEFAULT 'staff',   -- 'admin' | 'manager' | 'staff'
    created_at  TIMESTAMP DEFAULT NOW()
);
 
 
-- Warehouses belong to a company
CREATE TABLE warehouses (
    id          SERIAL PRIMARY KEY,
    company_id  INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    name        VARCHAR(255) NOT NULL,
    location    TEXT,
    is_active   BOOLEAN DEFAULT TRUE,   -- soft delete, don't remove historical data
    created_at  TIMESTAMP DEFAULT NOW()
);
CREATE INDEX idx_warehouses_company ON warehouses(company_id);
 
 
-- Suppliers: a company can have many suppliers
-- Products can have multiple suppliers (many-to-many via product_suppliers below)
CREATE TABLE suppliers (
    id              SERIAL PRIMARY KEY,
    company_id      INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    name            VARCHAR(255) NOT NULL,
    contact_email   VARCHAR(255),
    contact_phone   VARCHAR(50),
    lead_time_days  INTEGER,   -- average days to restock, used in stockout estimates
    created_at      TIMESTAMP DEFAULT NOW()
);
 
 
-- Products: scoped per company, SKU unique within a company
CREATE TABLE products (
    id                   SERIAL PRIMARY KEY,
    company_id           INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    name                 VARCHAR(255) NOT NULL,
    sku                  VARCHAR(100) NOT NULL,
    description          TEXT,
    price                NUMERIC(12, 2) NOT NULL CHECK (price >= 0),
    product_type         VARCHAR(50) DEFAULT 'standard',  -- 'standard' | 'bundle'
    low_stock_threshold  INTEGER DEFAULT 10,
    is_active            BOOLEAN DEFAULT TRUE,
    created_at           TIMESTAMP DEFAULT NOW(),
    updated_at           TIMESTAMP DEFAULT NOW(),
    UNIQUE (company_id, sku)   -- SKU unique per company, not globally
);
CREATE INDEX idx_products_company ON products(company_id);
CREATE INDEX idx_products_sku ON products(company_id, sku);
 
 
-- Many-to-many between products and suppliers
-- A product can have multiple suppliers (e.g. primary + backup supplier)
-- A supplier can supply multiple products
CREATE TABLE product_suppliers (
    id          SERIAL PRIMARY KEY,
    product_id  INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    supplier_id INTEGER NOT NULL REFERENCES suppliers(id) ON DELETE CASCADE,
    is_primary  BOOLEAN DEFAULT FALSE,  -- which supplier to show first in alerts
    UNIQUE (product_id, supplier_id)
);
CREATE INDEX idx_product_suppliers_product ON product_suppliers(product_id);
 
 
-- Inventory: current stock level per product per warehouse
CREATE TABLE inventory (
    id            SERIAL PRIMARY KEY,
    product_id    INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    warehouse_id  INTEGER NOT NULL REFERENCES warehouses(id) ON DELETE CASCADE,
    quantity      INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    updated_at    TIMESTAMP DEFAULT NOW(),
    UNIQUE (product_id, warehouse_id)   -- one row per product-warehouse pair
);
CREATE INDEX idx_inventory_warehouse ON inventory(warehouse_id);
CREATE INDEX idx_inventory_product ON inventory(product_id);
 
 
-- Append-only log of every inventory change
-- Never update or delete rows here - only insert
-- This is what lets us calculate sales velocity, audit changes, reconstruct history
CREATE TABLE inventory_ledger (
    id              SERIAL PRIMARY KEY,
    product_id      INTEGER NOT NULL REFERENCES products(id),
    warehouse_id    INTEGER NOT NULL REFERENCES warehouses(id),
    change_type     VARCHAR(50) NOT NULL,   -- 'sale' | 'restock' | 'adjustment' | 'transfer'
    quantity_delta  INTEGER NOT NULL,        -- negative = stock removed, positive = added
    quantity_after  INTEGER NOT NULL,        -- snapshot after the change
    reference_id    INTEGER,                 -- optional: links to an order or purchase order
    note            TEXT,
    created_at      TIMESTAMP DEFAULT NOW(),
    created_by      INTEGER REFERENCES users(id)
);
-- composite index on the fields we'll filter/sort by in the alerts query
CREATE INDEX idx_ledger_product_time ON inventory_ledger(product_id, warehouse_id, created_at DESC);
 
 
-- Bundle components: products that are made up of other products
-- Keeping it flat for now (no nested bundles) - can revisit later
CREATE TABLE bundle_components (
    id            SERIAL PRIMARY KEY,
    bundle_id     INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    component_id  INTEGER NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    quantity      INTEGER NOT NULL DEFAULT 1 CHECK (quantity > 0),
    UNIQUE (bundle_id, component_id),
    CHECK (bundle_id <> component_id)   -- prevent a bundle referencing itself
);
