// routes/alerts.js
const express = require('express');
const router = express.Router();
 
// how far back to look for 'recent' sales activity
// making this a named constant so it's obvious what it means and easy to change
const SALES_WINDOW_DAYS = 30;
 
// default page size for alerts - don't want to return 500 alerts in one response
const DEFAULT_LIMIT = 50;
 
 
// GET /api/companies/:companyId/alerts/low-stock
router.get('/companies/:companyId/alerts/low-stock', requireAuth, async (req, res) => {
  const { companyId } = req.params;
  const limit = Math.min(parseInt(req.query.limit) || DEFAULT_LIMIT, 100);
  const cursor = req.query.cursor ? parseInt(req.query.cursor) : null;
 
  // make sure the user can only see their own company's data
  if (req.user.companyId !== parseInt(companyId)) {
    return res.status(403).json({ error: 'Access denied' });
  }
 
  try {
    const db = req.app.locals.db;  // pg pool
 
    // single query using CTEs to keep it efficient
    //
    // the approach:
    //   1. calculate avg daily sales per (product, warehouse) from the ledger
    //   2. join that to inventory + products + warehouses
    //   3. filter to only low-stock items with recent sales
    //   4. pull in the primary supplier for each product
    //
    // doing this in one query instead of multiple round-trips
    // because the N+1 problem would be painful at scale
    const query = `
      WITH sales_velocity AS (
        -- calculate how many units sold per day on average
        -- only looking at the last ${SALES_WINDOW_DAYS} days
        SELECT
          product_id,
          warehouse_id,
          SUM(ABS(quantity_delta))::float / ${SALES_WINDOW_DAYS} AS avg_daily_sales
        FROM inventory_ledger
        WHERE
          change_type = 'sale'
          AND created_at >= NOW() - INTERVAL '${SALES_WINDOW_DAYS} days'
        GROUP BY product_id, warehouse_id
        -- if a product had zero sales, it won't appear here
        -- the JOIN below will filter those out
      ),
      primary_suppliers AS (
        -- get the primary supplier per product
        -- if none marked as primary, just take the first one
        SELECT DISTINCT ON (ps.product_id)
          ps.product_id,
          s.id   AS supplier_id,
          s.name AS supplier_name,
          s.contact_email
        FROM product_suppliers ps
        JOIN suppliers s ON s.id = ps.supplier_id
        ORDER BY ps.product_id, ps.is_primary DESC
      )
      SELECT
        p.id              AS product_id,
        p.name            AS product_name,
        p.sku,
        p.low_stock_threshold AS threshold,
        w.id              AS warehouse_id,
        w.name            AS warehouse_name,
        i.quantity        AS current_stock,
        sv.avg_daily_sales,
        -- calculate days until stockout
        -- floor so we don't imply false precision
        -- null if sales velocity is basically zero (sold < 1 unit in 30 days)
        CASE
          WHEN sv.avg_daily_sales > 0.1
          THEN FLOOR(i.quantity / sv.avg_daily_sales)::int
          ELSE NULL
        END               AS days_until_stockout,
        sup.supplier_id,
        sup.supplier_name,
        sup.contact_email AS supplier_email
      FROM inventory i
      JOIN products p ON p.id = i.product_id
      JOIN warehouses w ON w.id = i.warehouse_id
      -- inner join: drops products with no recent sales activity
      JOIN sales_velocity sv ON sv.product_id = i.product_id
                             AND sv.warehouse_id = i.warehouse_id
      LEFT JOIN primary_suppliers sup ON sup.product_id = p.id
      WHERE
        w.company_id  = $1
        AND w.is_active  = TRUE
        AND p.is_active  = TRUE
        AND i.quantity  <= p.low_stock_threshold   -- the actual low-stock check
        ${cursor ? 'AND i.id > $3' : ''}
      ORDER BY days_until_stockout ASC NULLS LAST, i.quantity ASC
      LIMIT $2
    `;
 
    const params = cursor ? [companyId, limit, cursor] : [companyId, limit];
    const { rows } = await db.query(query, params);
 
    // format into the expected response shape
    const alerts = rows.map(row => ({
      product_id:          row.product_id,
      product_name:        row.product_name,
      sku:                 row.sku,
      warehouse_id:        row.warehouse_id,
      warehouse_name:      row.warehouse_name,
      current_stock:       row.current_stock,
      threshold:           row.threshold,
      days_until_stockout: row.days_until_stockout,
      supplier: row.supplier_id ? {
        id:            row.supplier_id,
        name:          row.supplier_name,
        contact_email: row.supplier_email
      } : null
    }));
 
    // cursor for next page = last row's inventory id
    const nextCursor = rows.length === limit ? rows[rows.length - 1].product_id : null;
 
    return res.json({
      alerts,
      total_alerts: alerts.length,
      next_cursor: nextCursor   // null if this is the last page
    });
 
  } catch (err) {
    console.error('low-stock alert error:', err);
    return res.status(500).json({ error: 'Failed to fetch alerts' });
  }
});
 
module.exports = router;
