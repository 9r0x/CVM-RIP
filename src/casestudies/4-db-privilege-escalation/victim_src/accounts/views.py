from django.contrib.auth import authenticate, login
from django.http import HttpResponse, JsonResponse
from django.middleware.csrf import get_token

from .models import Account


def _account(request):
    try:
        return Account.objects.get(user_id=request.user.id)
    except Account.DoesNotExist:
        return None


def home(request):
    return HttpResponse("victim site - home. <a href='/login/'>login</a>")


def login_view(request):
    if request.method == "POST":
        user = authenticate(
            request,
            username=request.POST.get("username", ""),
            password=request.POST.get("password", ""),
        )
        if user is None:
            return HttpResponse("invalid credentials", status=401)
        login(request, user)
        return JsonResponse({"ok": True, "next": "/whoami/"})
    token = get_token(request)
    return HttpResponse(
        '<form method="post">'
        f'<input type="hidden" name="csrfmiddlewaretoken" value="{token}">'
        '<input name="username"><input name="password" type="password">'
        '<button>login</button></form>'
    )


def whoami(request):
    if not request.user.is_authenticated:
        return JsonResponse({"authenticated": False})
    acc = _account(request)
    if acc is None:
        return JsonResponse({"authenticated": True, "username": request.user.username})
    return JsonResponse(
        {
            "authenticated": True,
            "username": request.user.username,
            "is_staff": acc.is_staff,
            "is_admin": acc.is_admin,
            "plan": acc.plan,
            "tokens": acc.tokens,
        }
    )


def backoffice(request):

    if not request.user.is_authenticated:
        return HttpResponse("login required", status=401)
    acc = _account(request)
    if acc is None or not acc.is_staff:
        return HttpResponse("403: staff only", status=403)
    return HttpResponse(
        f"BACKOFFICE (staff area). account flags: is_staff={acc.is_staff}, "
        f"is_admin={acc.is_admin}, plan={acc.plan}, tokens={acc.tokens}"
    )


def backoffice_admin(request):

    if not request.user.is_authenticated:
        return HttpResponse("login required", status=401)
    acc = _account(request)
    if acc is None or not acc.is_staff:
        return HttpResponse("403: staff only", status=403)
    if not acc.is_admin:
        return HttpResponse("403: admin only", status=403)
    return HttpResponse(
        f"BACKOFFICE/ADMIN (full control). account flags: is_staff={acc.is_staff}, "
        f"is_admin={acc.is_admin}, plan={acc.plan}, tokens={acc.tokens}"
    )
