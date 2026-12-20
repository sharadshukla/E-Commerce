import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE_URL = (__ENV.BASE_URL || '').replace(/\/+$/, '');

if (!BASE_URL) {
    throw new Error('BASE_URL environment variable is required.');
}

// Safely parse JSON responses.
function parseJson(response) {
    try {
        return response.json();
    } catch {
        return null;
    }
}

export function runApplicationJourney() {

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

// End-of-test reports contain aggregated results, not execution logs.

// Render the summary without relying on the legacy metrics layout: k6 v2
// uses a newer machine-readable summary format. Keep the JSON unmodified.
function formatSummary(value, indent = '') {
    if (value === null || typeof value !== 'object') {
        return String(value);
    }

    return Object.entries(value).map(([key, item]) => {
        if (item !== null && typeof item === 'object') {
            return `${indent}${key}:\n${formatSummary(item, indent + '  ')}`;
        }
        const formatted = typeof item === 'number' && !Number.isInteger(item)
            ? Number(item.toPrecision(6))
            : item;
        return `${indent}${key}: ${formatted}`;
    }).join('\n');
}

export function createSummary(data, testType) {
    const report = [
        `E-Commerce - k6 ${testType} test results`,
        '=================================',
        `Application: ${BASE_URL}`,
        '',
        formatSummary(data),
        '',
    ].join('\n');

    const outputs = { stdout: report };
    if (__ENV.RESULTS_DIR) {
        const directory = __ENV.RESULTS_DIR.replace(/\/+$/, '');
        outputs[`${directory}/${testType}-test-results.txt`] = report;
        outputs[`${directory}/${testType}-test-results.json`] =
            JSON.stringify(data, null, 2) + '\n';
    }
    return outputs;
}
