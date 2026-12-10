# syntax=docker/dockerfile:1

# ---------------------------------------------------------------------------
# Frontend assets
# ---------------------------------------------------------------------------
FROM node:22-alpine AS frontend

WORKDIR /app

COPY package.json package-lock.json tsconfig.json vite.config.js tailwind.config.js postcss.config.js ./
COPY resources ./resources
COPY public ./public

RUN npm ci --ignore-scripts && npm run build

# ---------------------------------------------------------------------------
# PHP application (PHP-FPM)
# ---------------------------------------------------------------------------
FROM alpine:3.25 AS app

RUN echo "https://dl-cdn.alpinelinux.org/alpine/v3.22/community" >> /etc/apk/repositories \
    && apk add --no-cache \
       bash curl \
       php84 \
       php84-fpm \
       php84-pdo \
       php84-pdo_pgsql \
       php84-pgsql \
       php84-pecl-redis \
       php84-bcmath \
       php84-zip \
       php84-opcache \
       php84-pcntl \
       php84-mbstring \
       php84-xml \
       php84-dom \
       php84-simplexml \
       php84-xmlwriter \
       php84-xmlreader \
       php84-ctype \
       php84-tokenizer \
       php84-session \
       php84-openssl \
       php84-phar \
       php84-fileinfo \
       php84-curl \
       php84-iconv \
    && ln -sf /usr/bin/php84 /usr/bin/php \
    && ln -sf /usr/sbin/php-fpm84 /usr/sbin/php-fpm \
    && addgroup -g 10001 -S app \
    && adduser -u 10001 -S -G app -s /sbin/nologin app \
    && mkdir -p \
       /var/www/storage/logs \
       /var/www/storage/framework/sessions \
       /var/www/storage/framework/views \
       /var/www/storage/framework/cache/data \
       /var/www/storage/app/public \
       /var/www/bootstrap/cache \
       /run/php-fpm \
       /var/log/php84 \
    && chown -R app:app /var/www /run/php-fpm /var/log/php84

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
COPY docker/php.ini /etc/php84/conf.d/99-app.ini

WORKDIR /var/www

# Install PHP dependencies in their own layer so source changes do not rebuild them.
COPY composer.json composer.lock ./
RUN composer install --no-dev --no-interaction --no-scripts --prefer-dist --optimize-autoloader

COPY . .
COPY --from=frontend /app/public/build ./public/build
COPY docker/app-entrypoint.sh /usr/local/bin/app-entrypoint

RUN sed -i 's/\r$//' /usr/local/bin/app-entrypoint \
    && chmod +x /usr/local/bin/app-entrypoint \
    && mkdir -p \
       storage/logs \
       storage/framework/sessions \
       storage/framework/views \
       storage/framework/cache/data \
       storage/app/public \
       bootstrap/cache \
    && composer dump-autoload --no-dev --optimize --no-interaction \
    && find /etc/php84 -name 'www.conf' -exec sed -i 's/^listen = .*/listen = 0.0.0.0:9000/' {} + \
    && find /etc/php84 -name 'www.conf' -exec sed -i 's/^user = .*/user = app/' {} + \
    && find /etc/php84 -name 'www.conf' -exec sed -i 's/^group = .*/group = app/' {} + \
    && chown -R app:app /var/www

USER app

EXPOSE 9000

ENTRYPOINT ["/usr/local/bin/app-entrypoint"]
CMD ["php-fpm84", "-F"]

# ---------------------------------------------------------------------------
# Nginx (static files + reverse proxy)
# ---------------------------------------------------------------------------
FROM nginxinc/nginx-unprivileged:1.29-alpine AS nginx

# Pull patched OS packages; the base tag can lag behind Alpine security fixes.
USER root
RUN apk upgrade --no-cache
USER 101

COPY docker/nginx.conf /etc/nginx/conf.d/default.conf
RUN sed -i 's/\r$//' /etc/nginx/conf.d/default.conf

COPY --from=app /var/www/public /var/www/public
