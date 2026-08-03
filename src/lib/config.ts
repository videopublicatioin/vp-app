export const APP_CONFIG = {
    name: 'VP App',
    version: '2.1.1',
    build: process.env.NODE_ENV === 'development' ? 'Development' : 'Production',
    supportEmail: 'support@example.com',
    jiraDomain: process.env.NEXT_PUBLIC_JIRA_DOMAIN || 'servicedesk.example.com'
};
