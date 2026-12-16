import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE_URL = (__ENV.BASE_URL || '').replace(/\/+$/, '');

if (!BASE_URL) {
    throw new Error('BASE_URL environment variable is required.');
}

export const options = {
    vus: 1,
    duration: '30s',

    thresholds: {
        http_req_failed: ['rate==0'],
        http_req_duration: ['p(95)<2000'],
        checks: ['rate==1'],
    },
};

// Safely parse JSON responses.
function parseJson(response) {
    try {
        return response.json();
    } catch {
        return null;
    }
}

export default function () {

    // 1. Web application
    const homepage = http.get(`${BASE_URL}/`);

    check(homepage, {
        'Homepage returns HTTP 200': (r) => r.status === 200,
    });

    // 2. Catalogue categories
    const categories = http.get(`${BASE_URL}/api/catalogue/categories`);
    const categoryData = parseJson(categories);

    check(categories, {
        'Categories API returns HTTP 200': (r) => r.status === 200,
        'Category list is populated': () =>
            Array.isArray(categoryData) && categoryData.length > 0,
    });

    // 3. Catalogue products
    const products = http.get(`${BASE_URL}/api/catalogue/products`);
    const productData = parseJson(products);

    check(products, {
        'Products API returns HTTP 200': (r) => r.status === 200,
        'Product catalogue is populated': () =>
            Array.isArray(productData) && productData.length > 0,
    });

    // 4. User service
    const user = http.get(`${BASE_URL}/api/user/uniqueid`);
    const userData = parseJson(user);

    check(user, {
        'User API returns HTTP 200': (r) => r.status === 200,
        'Customer ID is generated': () =>
            typeof userData?.uuid === 'string' &&
            userData.uuid.length > 0,
    });

    sleep(1);
}