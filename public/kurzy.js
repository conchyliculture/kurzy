// All user-controlled data is inserted with .text() / .attr(), never as HTML.

function safe_link(url, text) {
    // Only http(s) targets become clickable; anything else (e.g. legacy
    // javascript: rows stored before the server-side check) is shown as text.
    if (/^https?:\/\//i.test(url)) {
        return $('<a>').attr('href', url).attr('rel', 'noopener noreferrer').text(text);
    }
    return $('<span>').text(text);
}

function show_message(target, css_class, text) {
    $(target).empty().append($('<div>').addClass(css_class).text(text));
}

function error_message(xhr, fallback) {
    if (xhr && xhr.responseJSON && xhr.responseJSON.msg) {
        return xhr.responseJSON.msg;
    }
    return fallback;
}

function show_liste(liste) {
    var table = $('<table>');
    var header = $('<tr>');
    ['Delete', 'Date', 'Short URL', 'Destination', 'Count'].forEach(function (title) {
        header.append($('<th>').text(title));
    });
    table.append(header);

    liste.forEach(function (elem) {
        var row = $('<tr>');
        var del = $('<a href="#">').text('x').on('click', function (e) {
            e.preventDefault();
            delete_short(elem.short);
        });
        row.append($('<td>').append(del));
        row.append($('<td>').text(elem.timestamp));
        row.append($('<td>').append(safe_link(elem.url, elem.short)));
        row.append($('<td>').append(safe_link(elem.url, elem.url)));
        row.append($('<td>').text(elem.counter));
        table.append(row);
    });

    $('#list').empty().append(table);
}

function delete_short(s) {
    var path = String(s).split('/').map(encodeURIComponent).join('/');
    $.ajax({
        type: 'POST',
        url: '/d/' + path,
        dataType: 'json',
        success: function () {
            Materialize.toast('Successfully deleted link', 4000);
            load_liste();
        },
        error: function (xhr) {
            Materialize.toast('Error deleting link', 4000);
            console.log(error_message(xhr, 'Unknown error'));
        }
    });
}

function load_liste() {
    $.ajax({
        type: 'GET',
        url: '/l/list',
        dataType: 'json',
        success: function (data) {
            if (data.list.length > 0) {
                show_liste(data.list);
            } else {
                $('#list').empty();
            }
        },
        error: function (xhr) {
            var panel = $('<div class="card-panel red darken-1">').append(
                $('<div class="row">').append(
                    $('<div class="col white-text">').text(error_message(xhr, 'Error loading list'))
                )
            );
            $('#list').empty().append(panel);
        }
    });
}

function kurzy_add(e) {
    e.preventDefault();
    var url = $('#urlfield').val();
    var surl = $('#shorturlfield').val();
    $.ajax({
        url: '/a/add',
        type: 'POST',
        dataType: 'json',
        data: {'url': url, 'shorturl': surl},
        success: function (res) {
            Materialize.toast('Successfully added link', 4000);
            var link = document.location.origin + '/' + res.short;
            $('#add_result').empty().append(
                $('<div class="col s12">')
                    .text('Successfully added short link ')
                    .append($('<a>').attr('href', link).text(link))
            );
        },
        error: function (xhr) {
            Materialize.toast('Error adding link', 4000);
            show_message('#add_result', 'col s12 invalid',
                         'Error adding short link: ' + error_message(xhr, 'Unknown error'));
            $('#shorturlfield').addClass('invalid').attr('aria-invalid', 'true');
        }
    });
}

function kurzy_logout() {
    $.ajax({
        url: '/l/logout',
        type: 'POST',
        dataType: 'json',
        success: function () {
            location.reload();
        },
        error: function (xhr) {
            console.log(error_message(xhr, 'Logout failed'));
            location.reload();
        }
    });
}

function kurzy_login(e) {
    e.preventDefault();
    var pwd = $('#password').val();
    $.ajax({
        url: '/l/login',
        type: 'POST',
        dataType: 'json',
        data: {'password': pwd},
        success: function () {
            location.reload();
        },
        error: function (xhr) {
            Materialize.toast(error_message(xhr, 'Login Failed'), 4000);
        }
    });
}
