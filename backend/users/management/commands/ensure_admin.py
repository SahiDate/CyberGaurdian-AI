import os

from django.core.management.base import BaseCommand
from django.db.models import Q

from users.models import User


class Command(BaseCommand):
    help = 'Creates the super admin from ADMIN_USERNAME, ADMIN_EMAIL and ADMIN_PASSWORD if it does not exist.'

    def handle(self, *args, **options):
        username = os.environ.get('ADMIN_USERNAME', '').strip()
        email = os.environ.get('ADMIN_EMAIL', '').strip()
        password = os.environ.get('ADMIN_PASSWORD', '')

        if not (username and email and password):
            self.stdout.write('ensure_admin: ADMIN_USERNAME, ADMIN_EMAIL or ADMIN_PASSWORD not set, skipping.')
            return

        # Never overwrite an existing account or its password
        if User.objects.filter(Q(username__iexact=username) | Q(email__iexact=email)).exists():
            self.stdout.write('ensure_admin: an account with that username or email already exists, skipping.')
            return

        User.objects.create_user(
            username=username,
            email=email,
            password=password,
            role='SUPER_ADMIN',
            status='ACTIVE',
            is_active=True,
            is_email_verified=True,
            is_staff=True,
            is_superuser=True,
        )
        self.stdout.write('ensure_admin: admin account created.')
