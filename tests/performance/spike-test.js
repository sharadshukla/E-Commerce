import { runApplicationJourney, createSummary } from './common.js';

// Abruptly increase from 10 to 80 VUs, then observe the return to baseline.
export const options = {
    scenarios: {
        sudden_spike: {
            executor: 'ramping-vus',
            startVUs: 0,
            stages: [
                { duration: '30s', target: 10 },
                { duration: '30s', target: 10 },
                { duration: '5s', target: 80 },
                { duration: '30s', target: 80 },
                { duration: '5s', target: 10 },
                { duration: '1m', target: 10 },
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
    return createSummary(data, 'spike');
}
