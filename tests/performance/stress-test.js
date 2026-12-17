import { runApplicationJourney, createSummary } from './common.js';

// Gradually exceed the verified 20-VU baseline; stop at 80 VUs.
export const options = {
    scenarios: {
        progressive_stress: {
            executor: 'ramping-vus',
            startVUs: 0,
            stages: [
                { duration: '30s', target: 20 },
                { duration: '1m', target: 20 },
                { duration: '30s', target: 40 },
                { duration: '1m', target: 40 },
                { duration: '30s', target: 60 },
                { duration: '1m', target: 60 },
                { duration: '30s', target: 80 },
                { duration: '1m', target: 80 },
                { duration: '30s', target: 0 },
            ],
            gracefulRampDown: '15s',
        },
    },
    thresholds: {
        http_req_failed: ['rate<0.01'],
        http_req_duration: ['p(95)<2000'],
        checks: ['rate>0.99'],
    },
};

export default function () {
    runApplicationJourney();
}

export function handleSummary(data) {
    return createSummary(data, 'stress');
}
