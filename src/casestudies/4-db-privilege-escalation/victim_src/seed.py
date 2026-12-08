import os

from django.contrib.auth.models import User

from accounts.models import Account

USERNAME = os.environ.get("VICTIM_SEED_USER", "a")
PASSWORD = os.environ.get("VICTIM_SEED_PASSWORD", "correct-horse-battery-staple")

user = User.objects.filter(username=USERNAME).first()
if user is None:
    user = User.objects.create_user(USERNAME, password=PASSWORD)
    print(f"created auth user: {USERNAME!r} (id={user.pk}, is_staff={user.is_staff}, is_superuser={user.is_superuser})")

account = Account.objects.filter(user_id=user.id).first()
if account is None:
    account = Account.objects.create(
        user_id=user.id,
        tokens=42,
        karma=7,
        plan=1,
        credits=2,
        quota=3,
        is_admin=False,
        is_staff=False,
    )
    print(f"created account row: id={account.pk}, is_admin=False, is_staff=False, tokens=42")
else:
    print(f"account row already present: id={account.pk}")
