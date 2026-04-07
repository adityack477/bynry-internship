from flask import request, jsonify
from sqlalchemy.exc import IntegrityError
from decimal import Decimal, InvalidOperation
from functools import wraps
 
 
def require_auth(f):
    @wraps(f)
    def decorated(*args, **kwargs):
        token = request.headers.get('Authorization')
        if not token or not validate_token(token):
            return jsonify({'error': 'Unauthorized'}), 401
        return f(*args, **kwargs)
    return decorated
 
 
@app.route('/api/products', methods=['POST'])
@require_auth
def create_product():
    data = request.get_json(silent=True)
 
    if not data:
        return jsonify({'error': 'Expected a JSON body'}), 400
 
    # reject payloads that are suspiciously large
    if request.content_length and request.content_length > 10_000:
        return jsonify({'error': 'Payload too large'}), 413
 
    # check required fields upfront so we give a useful error
    required = ['name', 'sku', 'price', 'warehouse_id']
    missing = [f for f in required if not data.get(f)]
    if missing:
        return jsonify({'error': f'Missing fields: {missing}'}), 400
 
    # use Decimal for price to avoid float precision issues with money
    try:
        price = Decimal(str(data['price']))
        if price < 0:
            return jsonify({'error': 'Price must be >= 0'}), 400
    except InvalidOperation:
        return jsonify({'error': 'Price must be a valid number'}), 400
 
    # initial_quantity is optional - default to 0
    # (valid case: adding a product to catalog before stock arrives)
    qty = data.get('initial_quantity', 0)
    try:
        qty = int(qty)
        if qty < 0:
            return jsonify({'error': 'Quantity cannot be negative'}), 400
    except (TypeError, ValueError):
        return jsonify({'error': 'Quantity must be a whole number'}), 400
 
    # verify warehouse exists AND belongs to the authenticated user's company
    # just checking it exists isn't enough - need to prevent cross-company writes
    warehouse = Warehouse.query.filter_by(
        id=data['warehouse_id'],
        company_id=current_user.company_id  # from auth middleware
    ).first()
    if not warehouse:
        return jsonify({'error': 'Warehouse not found'}), 404
 
    try:
        product = Product(
            name=data['name'].strip(),
            sku=data['sku'].strip().upper(),
            price=price,
            company_id=current_user.company_id,
            description=data.get('description', ''),
        )
        db.session.add(product)
 
        # flush gets us the product ID without committing yet
        # this way both records go into one atomic commit below
        db.session.flush()
 
        inventory = Inventory(
            product_id=product.id,
            warehouse_id=data['warehouse_id'],
            quantity=qty
        )
        db.session.add(inventory)
 
        # single commit - both product and inventory saved atomically
        # if this fails, neither gets persisted
        db.session.commit()
 
        return jsonify({
            'message': 'Product created',
            'product_id': product.id,
            'sku': product.sku
        }), 201
 
    except IntegrityError:
        # catches duplicate SKU at the DB level
        # relying on the UNIQUE constraint here (not just a pre-check)
        # because a pre-check alone has a race condition under concurrent requests
        db.session.rollback()
        return jsonify({'error': f"SKU '{data['sku']}' already exists"}), 409
 
    except Exception as e:
        db.session.rollback()
        app.logger.error(f'create_product error: {e}')
        return jsonify({'error': 'Something went wrong on our end'}), 500
