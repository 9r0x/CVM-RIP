from django.db import models


class Account(models.Model):

    user_id = models.BigIntegerField(unique=True)
    tokens = models.BigIntegerField(default=0)
    karma = models.BigIntegerField(default=0)
    created = models.DateTimeField(auto_now_add=True)
    plan = models.IntegerField(default=0)
    credits = models.IntegerField(default=0)
    quota = models.IntegerField(default=0)
    is_admin = models.BooleanField(default=False)
    is_staff = models.BooleanField(default=False)

    def __str__(self):
        return f"account#{self.pk}(user={self.user_id})"
