module.exports = {
  apps: [{
    name: 'uploader-api',
    script: 'src/index.js',
    cwd: __dirname,
    exec_mode: 'fork',
    instances: 1,
    autorestart: true,
    max_memory_restart: '256M',
    env_production: {
      NODE_ENV: 'production',
      APP_ENV: 'production',
      PORT: 8791,
      ENV_FILE: '/var/www/html/uploader/shared/.env',
    },
    out_file: '/var/www/html/uploader/shared/logs/uploader-api.out.log',
    error_file: '/var/www/html/uploader/shared/logs/uploader-api.error.log',
    merge_logs: true,
  }],
};
